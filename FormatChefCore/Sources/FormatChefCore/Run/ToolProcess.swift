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
    private let onLine: @Sendable (String) -> Void
    private let lock = NSLock()
    private var outputBuffer = Data()
    private var errorBuffer = Data()
    private var errorLines: [String] = []
    private var status: Int32?
    private var openPipes = 2
    private var isPaused = false
    private var exit: Exit?
    private var waiter: CheckedContinuation<Exit, Never>?

    /// `onLine` gets each line of stdout, on a queue of its own.
    public init(_ tool: URL, arguments: [String], directory: URL? = nil, onLine: @escaping @Sendable (String) -> Void = { _ in }) {
        self.onLine = onLine
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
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
            closePipes()
            throw error
        }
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
    public func pause() {
        lock.withLock { isPaused = true }
        signal(SIGSTOP)
    }

    public func resume() {
        lock.withLock { isPaused = false }
        signal(SIGCONT)
    }

    /// Asks it to end. A paused process has to be woken to hear it.
    public func stop() {
        signal(SIGTERM)
        signal(SIGCONT)
    }

    private func signal(_ number: Int32) {
        lock.lock()
        defer { lock.unlock() }
        // Once it has ended, its number may belong to another process.
        guard status == nil, process.isRunning else { return }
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
