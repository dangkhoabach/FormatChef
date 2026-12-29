import Foundation

/// The whole list counted once, for everything that shows figures about all of it. With ten thousand files each of those counting by itself, and
/// again for every file that changes, stops the window.
public struct QueueSum: Equatable, Sendable {
    /// Being converted or paused.
    public private(set) var active: Set<UUID> = []
    /// Those, and what waits for its turn.
    public private(set) var working: Set<UUID> = []
    public private(set) var finished: Set<UUID> = []
    /// What went wrong, and what can't be converted at all.
    public private(set) var failed: Set<UUID> = []
    public private(set) var isReading = false
    /// Pictures out of a film for which the disk is too full.
    public private(set) var lacksRoom = false

    // Before and after of every file whose new size is known or can be told, for the two bars above the list.
    public private(set) var before: Int64 = 0
    public private(set) var after: Int64 = 0
    /// How many files that are.
    public private(set) var measured = 0
    /// Of all the new files together, how much is on the disk: 0 to 1.
    public private(set) var written = 0.0

    // Of what was asked for since nothing was running: how many files there are and how many are through, well or not.
    public private(set) var batch = 0
    public private(set) var batchFinished = 0
    /// Until everything asked for is done, as far as that can be told.
    public private(set) var secondsLeft: Double?
    /// Of the first file that is being converted: how much faster than it plays.
    public private(set) var speed: Double?

    // What Convert would start.
    public private(set) var ready = 0
    /// What all of those become, when it is the same.
    public private(set) var format: OutputFormat?
    /// Films to be made from pictures, and from how many.
    public private(set) var films = 0
    public private(set) var filmPictures = 0
    /// Films pictures are to be taken out of, and how many pictures; nil when nobody can tell beforehand.
    public private(set) var takenFrom = 0
    public private(set) var takenPictures: Int? = 0

    public var isWorking: Bool { !working.isEmpty }
    public var allDone: Bool { !isWorking && ready == 0 }

    init() {}

    @MainActor
    init(_ jobs: [ConversionJob], batch asked: Set<UUID>) {
        var bytes = 0.0, waitingWork = 0.0, pace: Double?, formats = Set<OutputFormat>()
        for job in jobs {
            let state = job.state
            if asked.contains(job.id), state != .ready, state != .cancelled { batch += 1 }
            switch state {
            case .reading: isReading = true
            case .unusable: failed.insert(job.id)
            case .ready:
                if job.lacksRoom { lacksRoom = true }
                guard job.canStart else { break }
                ready += 1
                formats.insert(job.settings.format)
                if job.isSequence {
                    films += 1
                    filmPictures += job.pictureCount ?? 0
                } else if job.settings.takesFrames {
                    takenFrom += 1
                    takenPictures = job.pictureCount.flatMap { count in takenPictures.map { $0 + count } }
                }
            case .waiting:
                working.insert(job.id)
                if job.isHeavy { waitingWork += job.work }
            case .running, .paused:
                working.insert(job.id)
                active.insert(job.id)
                let progress = job.progress
                if state == .running, speed == nil { speed = progress.speed }
                if let left = progress.secondsLeft {
                    secondsLeft = max(secondsLeft ?? 0, left)
                    if pace == nil, left > 0, job.isHeavy { pace = job.work * (1 - progress.fraction) / left }
                }
                if progress.stage == .converting, let expected = job.expectedBytes { bytes += Double(expected) * progress.fraction }
            case .done(let result):
                finished.insert(job.id)
                bytes += Double(result.bytes)
            case .failed: failed.insert(job.id)
            case .cancelled: break
            }
            if let size = job.originalBytes, let expected = job.expectedBytes {
                before += size
                after += expected
                measured += 1
            }
        }
        if after > 0 { written = bytes / Double(after) }
        if ready > 0, formats.count == 1 { format = formats.first }
        batchFinished = batch - working.count(where: asked.contains)
        // What waits is taken to go as fast as what runs, work for work.
        if waitingWork > 0 { secondsLeft = secondsLeft.flatMap { left in pace.flatMap { $0 > 0 ? left + waitingWork / $0 : nil } } }
    }
}
