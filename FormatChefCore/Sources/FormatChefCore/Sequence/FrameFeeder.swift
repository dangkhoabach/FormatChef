import Foundation

/// Hands the pictures of a sequence to ffmpeg as frames, in their order, each exactly once. Several are read at a time, but only as many
/// as there is room for: ten thousand pictures take no more memory than a hundred.
///
/// `@unchecked Sendable`: everything that changes is touched only while holding `state`.
final class FrameFeeder: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        /// Every picture went out.
        case done
        case stopped
        /// ffmpeg doesn't read any more: what it said tells why.
        case refused
        case unreadable(URL)
        /// The pictures in the raw files are too small: start over, and make them anew.
        case needsDeveloping
    }

    /// Frames read ahead, beyond the one each thread works on.
    private static let ahead = 2

    /// ffmpeg reads from its other end.
    let pipe = Pipe()
    private let files: [URL]
    private let shape: FrameShape
    private let shared: PictureReader.Shared
    private let threads: Int
    private let onFrame: @Sendable (Int) -> Void

    private let state = NSCondition()
    /// The next picture to read, and how many went out.
    private var next = 0, sent = 0
    private var ready: Set<Int> = []
    private var isPaused = false
    private var outcome: Outcome?

    /// `onFrame` hears how many went out, on a thread of its own.
    init(_ files: [URL], shape: FrameShape, developsRaw: Bool = false, tools: MediaTools, onFrame: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.files = files
        self.shape = shape
        self.onFrame = onFrame
        threads = Self.threads(files, shape, developsRaw: developsRaw)
        shared = PictureReader.Shared(shape: shape, developsRaw: developsRaw, memory: MemoryBudget(Self.memory), isDamagedJPEG: tools.isDamagedJPEG)
    }

    /// The decoder for JPEG is done with four at a time; what the processor reads itself gains from two more. Two cores stay free for the rest of the Mac.
    private static func threads(_ files: [URL], _ shape: FrameShape, developsRaw: Bool) -> Int {
        guard !developsRaw else { return 1 }
        let jpegs = JPEGReader.isThere ? files.count { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) } : 0
        // Frames larger than 4K take so much room that fewer have to do.
        let room = 400_000_000 / (shape.size.pixels * 4 + shape.bytes)
        return min(jpegs * 2 > files.count ? 4 : 6, max(2, min(room, ProcessInfo.processInfo.activeProcessorCount - 2)), max(1, files.count))
    }

    /// For the pictures being read; the frames waiting and ffmpeg come on top.
    private static let memory = 700_000_000

    func pause() { change { isPaused = true } }
    func resume() { change { isPaused = false } }
    func stop() { end(.stopped) }

    private func change(_ body: () -> Void) {
        state.lock()
        body()
        state.broadcast()
        state.unlock()
    }

    /// The first reason to end is the one that counts.
    private func end(_ reason: Outcome) {
        change { outcome = outcome ?? reason }
        shared.memory.close()
    }

    /// Runs until every picture went out or there is a reason to stop, and closes the pipe, which is how ffmpeg learns that there are no more.
    func run() async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { [self] in
                    let frames = (0..<(threads + Self.ahead)).map { _ in UnsafeMutableRawPointer.allocate(byteCount: shape.bytes, alignment: 16_384) }
                    let window = Frames(places: frames), readers = DispatchGroup()
                    for _ in 0..<threads {
                        readers.enter()
                        let thread = Thread { [self] in
                            read(to: window)
                            readers.leave()
                        }
                        thread.qualityOfService = .utility
                        thread.start()
                    }
                    send(from: window)
                    try? pipe.fileHandleForWriting.close()
                    let outcome = state.withLock { self.outcome } ?? .done
                    // A picture somebody is still reading holds nobody up, however long it takes on a busy Mac. Only starting over waits, or there would be twice as many.
                    if outcome == .needsDeveloping { readers.wait() }
                    readers.notify(queue: .global(qos: .utility)) { window.places.forEach { $0.deallocate() } }
                    continuation.resume(returning: outcome)
                }
            }
        } onCancel: {
            stop()
        }
    }

    /// Room for the frames, used over and over: picture 8 goes where picture 0 was when there are eight places.
    private struct Frames: @unchecked Sendable {
        let places: [UnsafeMutableRawPointer]
        subscript(number: Int) -> UnsafeMutableRawPointer { places[number % places.count] }
    }

    private func read(to frames: Frames) {
        let reader = PictureReader(shared)
        while let number = takeNext(room: frames.places.count) {
            do {
                try reader.read(files[number], to: frames[number])
                change { _ = ready.insert(number) }
            } catch {
                end((error as? PictureReader.Problem) == .needsDeveloping ? .needsDeveloping : .unreadable(files[number]))
            }
        }
    }

    /// Waits until there is a place to put the next picture. Nil when there are no more, or no reason to go on.
    private func takeNext(room: Int) -> Int? {
        state.lock()
        defer { state.unlock() }
        while outcome == nil, next < files.count, isPaused || next >= sent + room { state.wait() }
        guard outcome == nil, next < files.count else { return nil }
        next += 1
        return next - 1
    }

    private func send(from frames: Frames) {
        let output = pipe.fileHandleForWriting.fileDescriptor
        // ffmpeg may end first: that is an error to look into, not a signal that ends the app.
        _ = fcntl(output, F_SETNOSIGPIPE, 1)
        for number in files.indices {
            state.lock()
            // A paused film gets no more frames. ffmpeg itself keeps running: held by a signal, it loses some that the Mac's encoder was working on.
            while outcome == nil, isPaused || !ready.contains(number) { state.wait() }
            let goesOn = outcome == nil
            ready.remove(number)
            state.unlock()
            guard goesOn else { return }

            var done = 0
            while done < shape.bytes {
                let count = write(output, frames[number] + done, shape.bytes - done)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return end(.refused) }
                done += count
            }
            change { sent = number + 1 }
            onFrame(number + 1)
        }
    }
}
