import Foundation

/// One child process: its output line by line while it runs, and pausing, resuming and stopping it.
///
/// `@unchecked Sendable`: everything that changes is touched only while holding `lock`, since the pipes'
/// handlers and the termination handler run on queues Foundation owns.
public final class ToolProcess: @unchecked Sendable {
    public struct Exit: Sendable {
        public var status: Int32
        /// The last lines of what it wrote to stderr.
        public var errorLines: [String]
        public var succeeded: Bool { status == 0 }
    }

    /// How many lines of stderr are kept.
    public static let keptLines = 200

    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    /// What the tool reads from; nothing when there is none.
    private let input: FileHandle?
    private let onLine: @Sendable (String) -> Void
    private let lock = NSLock()
    private var outputBuffer = Data()
    private var errorBuffer = Data()
    private var errorLines: [String] = []
    private var status: Int32?
    private var openPipes = 2
    private var isPaused = false
    /// Lets a paused process go for a moment now and then.
    private var breaths: DispatchSourceTimer?
    private let breathInterval: Double
    private var exit: Exit?
    private var waiter: CheckedContinuation<Exit, Never>?

    /// `onLine` gets each line of stdout, on a queue of its own. `input` is closed here once the tool has it, so that whoever writes
    /// to the other end hears when the tool has ended.
    public init(_ tool: URL, arguments: [String], directory: URL? = nil, environment: [String: String] = [:], input: FileHandle? = nil, breathInterval: Double = 20, onLine: @escaping @Sendable (String) -> Void = { _ in }) {
        self.onLine = onLine
        self.input = input
        self.breathInterval = breathInterval
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if !environment.isEmpty { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
        process.standardInput = input ?? FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = errorPipe
    }

    /// Runs the tool to its end; cancelling the task stops it.
    public func run() async throws -> Exit {
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] in self?.read($0, isOutput: true) }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] in self?.read($0, isOutput: false) }
        process.terminationHandler = { [weak self] in self?.ended($0.terminationStatus) }
        do {
            try process.run()
        } catch {
            try? input?.close()
            closePipes()
            throw error
        }
        try? input?.close()
        if lock.withLock({ isPaused }) { signal(SIGSTOP) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Exit, Never>) in
                lock.lock()
                if let exit {
                    lock.unlock()
                    continuation.resume(returning: exit)
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            stop()
        }
    }

    /// Before it runs, too: it stops as soon as it has started.
    ///
    /// The encoder of the Mac runs outside ffmpeg. When ffmpeg doesn't answer it for about a minute, it drops the frames it was
    /// working on, and ffmpeg takes the film for complete: it is let go for a moment every so often, long before that.
    public func pause() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + breathInterval, repeating: breathInterval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.breathe() }
        lock.withLock {
            isPaused = true
            breaths?.cancel()
            breaths = timer
        }
        timer.activate()
        signal(SIGSTOP)
    }

    public func resume() {
        endPause()
        signal(SIGCONT)
    }

    /// Asks it to end. A paused process has to be woken to hear it.
    public func stop() {
        endPause()
        signal(SIGTERM)
        signal(SIGCONT)
        // ffmpeg finishes the file first, which takes a while for a large one, and nobody wants it any more.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.signal(SIGKILL) }
    }

    private func endPause() {
        lock.withLock {
            isPaused = false
            breaths?.cancel()
            breaths = nil
        }
    }

    private func breathe() {
        signal(SIGCONT)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.signal(SIGSTOP, onlyIfPaused: true) }
    }

    private func signal(_ number: Int32, onlyIfPaused: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        // Once it has ended, its number may belong to another process.
        guard status == nil, process.isRunning, isPaused || !onlyIfPaused else { return }
        kill(process.processIdentifier, number)
    }

    private func read(_ handle: FileHandle, isOutput: Bool) {
        let data = handle.availableData
        var lines: [String] = []
        lock.lock()
        if data.isEmpty {
            handle.readabilityHandler = nil
            openPipes -= 1
        } else if isOutput {
            outputBuffer.append(data)
            lines = Self.takeLines(&outputBuffer)
        } else {
            errorBuffer.append(data)
            keep(Self.takeLines(&errorBuffer))
        }
        lock.unlock()
        lines.forEach(onLine)
        if data.isEmpty { finishIfDone() }
    }

    private func ended(_ code: Int32) {
        lock.lock()
        status = code
        breaths?.cancel()
        breaths = nil
        lock.unlock()
        finishIfDone()
    }

    /// Done once the process has ended and both pipes are empty: the end of the process alone may arrive before its last lines.
    private func finishIfDone() {
        lock.lock()
        guard let status, openPipes == 0, exit == nil else { return lock.unlock() }
        let lastLine = outputBuffer.isEmpty ? nil : String(decoding: outputBuffer, as: UTF8.self)
        if !errorBuffer.isEmpty { keep([String(decoding: errorBuffer, as: UTF8.self)]) }
        outputBuffer.removeAll()
        errorBuffer.removeAll()
        let exit = Exit(status: status, errorLines: errorLines)
        self.exit = exit
        let waiter = waiter
        self.waiter = nil
        lock.unlock()
        // Closed here, not when the object goes: an app may have only 256 files open.
        closePipes()
        if let lastLine { onLine(lastLine) }
        waiter?.resume(returning: exit)
    }

    private func closePipes() {
        for pipe in [outputPipe, errorPipe] {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
    }

    private func keep(_ lines: [String]) {
        errorLines += lines
        if errorLines.count > Self.keptLines { errorLines.removeFirst(errorLines.count - Self.keptLines) }
    }

    /// The complete lines at the start of the buffer. ffmpeg ends some with a carriage return.
    private static func takeLines(_ buffer: inout Data) -> [String] {
        guard let last = buffer.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) else { return [] }
        let complete = buffer[buffer.startIndex...last]
        buffer = Data(buffer[buffer.index(after: last)...])
        return complete.split(whereSeparator: { $0 == 0x0A || $0 == 0x0D }).map { String(decoding: $0, as: UTF8.self) }
    }
}
