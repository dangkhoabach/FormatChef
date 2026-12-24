import Foundation
import Observation

/// One file in the queue.
@MainActor
@Observable
public final class ConversionJob: Identifiable {
    public enum State: Hashable, Sendable {
        /// Its details are being read.
        case reading
        /// Can't be converted at all; it stays in the list to say why.
        case unusable(ConversionFailure)
        /// In the list, not asked for yet.
        case ready
        case waiting
        case running
        case paused
        case done(ConversionResult)
        case failed(ConversionFailure)
        case cancelled
    }

    public nonisolated let id = UUID()
    public let source: URL
    public internal(set) var info: MediaInfo?
    public internal(set) var state: State = .reading
    public internal(set) var progress = ConversionProgress()
    public internal(set) var log = Converter.Log()
    /// Which preset the settings came from; nil once they were changed by hand.
    public internal(set) var presetID: String?
    public internal(set) var settings: ConversionSettings
    public internal(set) var options = FileOptions()
    /// About what the new file will weigh, before it is made; nil until it is known, or when there is no telling.
    public internal(set) var estimate: Int64?

    @ObservationIgnored var wasEstimated = false
    @ObservationIgnored var wasChanged = false
    @ObservationIgnored var converter: Converter?
    @ObservationIgnored var task: Task<Void, Never>?

    init(source: URL, preset: Preset) {
        self.source = source
        presetID = preset.id
        settings = preset.settings
    }

    /// Settings may change while nothing is being written with them.
    public var isEditable: Bool {
        switch state { case .ready, .done, .failed, .cancelled: true; default: false }
    }

    /// What the new file weighs, or will as far as can be told.
    public var expectedBytes: Int64? {
        switch state {
        case .done(let result): result.bytes
        case .running, .paused: progress.expectedBytes ?? estimate
        case .ready, .waiting: estimate
        default: nil
        }
    }

    public var isActive: Bool { state == .running || state == .paused }

    /// Whether Convert would take it.
    public var canStart: Bool { state == .ready && fits }

    /// Whether the file can become what the settings ask for.
    public var fits: Bool { info.map(settings.format.accepts) ?? false }

    /// Encoding a picture that moves keeps the whole encoder busy: two at once take as long as one after the other.
    var isHeavy: Bool {
        guard let info else { return false }
        switch settings.format.family {
        case .animation: return true
        case .video: return !CommandPlanner.keepsVideo(info, settings: settings, options: options)
        case .audio, .image: return false
        }
    }

    /// How much there is to do, in seconds of 1080p film at 30 pictures a second: a 4K film takes as long as
    /// several smaller ones. Rough, and only ever compared with other files on the same Mac.
    var work: Double {
        guard isHeavy, let info, let video = info.video else { return 1 }
        let seconds = options.cut?.duration ?? info.duration ?? 1
        let isAnimation = settings.format.family == .animation
        let size = isAnimation ? video.size : CommandPlanner.outputSize(of: video.size, maxShortSide: settings.video.maxShortSide)
        let frameRate = min(video.frameRate, (isAnimation ? settings.animation.frameRate : settings.video.maxFrameRate) ?? .infinity)
        // Half the work is reading the original, half writing the new file.
        let pixels = Double(video.size.pixels + size.pixels) / 2
        let encoder = switch isAnimation ? .copy : settings.video.codec {
        case .vp9: 6.0
        case .av1, .proRes: 1.5
        case .h264, .hevc, .copy: 1.0
        }
        return max(0.1, seconds * pixels / (1920 * 1080) * frameRate / 30 * encoder)
    }
}

/// The list of files and what runs when: one video at a time, sound and pictures side by side.
@MainActor
@Observable
public final class ConversionQueue {
    public private(set) var jobs: [ConversionJob] = []
    /// Nothing new starts and what runs is stopped where it is.
    public private(set) var isPaused = false
    /// The preset new files of each kind get.
    public var presets: [MediaKind: Preset] = [:]
    /// Where results go; nil puts each beside its original.
    public var folder: URL?
    /// Called when the last file asked for is done.
    @ObservationIgnored public var onFinished: (() -> Void)?

    @ObservationIgnored private let tools: MediaTools
    @ObservationIgnored private let temporaryFiles: TemporaryFiles
    @ObservationIgnored private let lightLimit: Int
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored private var estimating: (job: UUID, task: Task<Void, Never>)?
    /// What was asked for since nothing was running: what the overall progress counts.
    private var batch: Set<UUID> = []

    public init(tools: MediaTools, temporaryFiles: TemporaryFiles, lightLimit: Int = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) {
        self.tools = tools
        self.temporaryFiles = temporaryFiles
        self.lightLimit = lightLimit
    }

    // MARK: - The list

    public var isWorking: Bool { jobs.contains { $0.isActive || $0.state == .waiting } }
    public var startable: [ConversionJob] { jobs.filter(\.canStart) }

    /// Adds files; one already waiting in the list is not added twice.
    @discardableResult
    public func add(_ files: [URL]) -> [ConversionJob] {
        let listed = Set(jobs.filter { job in
            switch job.state { case .done, .failed, .cancelled: false; default: true }
        }.map(\.source.standardizedFileURL))
        var seen = listed
        let added = files.map(\.standardizedFileURL).filter { seen.insert($0).inserted }.map {
            ConversionJob(source: $0, preset: presets[.video] ?? .initial(for: .video))
        }
        jobs += added
        read(added)
        return added
    }

    /// A few at a time: a folder of a thousand pictures must not start a thousand ffprobes.
    private func read(_ added: [ConversionJob]) {
        let tools = tools
        Task {
            await withTaskGroup(of: Void.self) { group in
                for (number, job) in added.enumerated() {
                    if number >= 6 { await group.next() }
                    let source = job.source
                    group.addTask {
                        let outcome: Result<MediaInfo, ConversionFailure>
                        do { outcome = .success(try await tools.inspect(source)) } catch { outcome = .failure(error as? ConversionFailure ?? .unreadable) }
                        await self.finishReading(job, outcome)
                    }
                }
            }
        }
    }

    private func finishReading(_ job: ConversionJob, _ outcome: Result<MediaInfo, ConversionFailure>) {
        switch outcome {
        case .success(let info):
            let preset = presets[info.kind] ?? .initial(for: info.kind)
            job.info = info
            job.presetID = preset.id
            job.settings = preset.settings
            job.state = .ready
            estimateNext()
        case .failure(let failure):
            job.state = .unusable(failure)
        }
    }

    public func remove(_ ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) { stop(job) }
        if let job = estimating?.job, ids.contains(job) { stopEstimating() }
        jobs.removeAll { ids.contains($0.id) }
        startWaiting()
        estimateNext()
    }

    public func removeFinished() {
        jobs.removeAll { if case .done = $0.state { true } else { false } }
    }

    /// The order is the order they run in.
    public func move(_ ids: Set<UUID>, before target: UUID?) {
        let moving = jobs.filter { ids.contains($0.id) }
        var rest = jobs.filter { !ids.contains($0.id) }
        let position = target.flatMap { target in rest.firstIndex { $0.id == target } } ?? rest.count
        rest.insert(contentsOf: moving, at: position)
        jobs = rest
    }

    // MARK: - Settings

    public func apply(_ preset: Preset, to ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) && job.isEditable {
            guard let info = job.info, preset.settings.format.accepts(info) else { continue }
            job.presetID = preset.id
            job.settings = preset.settings
            renew(job)
        }
    }

    public func change(_ ids: Set<UUID>, _ body: (inout ConversionSettings) -> Void) {
        for job in jobs where ids.contains(job.id) && job.isEditable {
            var settings = job.settings
            body(&settings)
            guard settings != job.settings else { continue }
            job.settings = settings
            job.presetID = nil
            renew(job)
        }
    }

    public func changeOptions(_ id: UUID, _ body: (inout FileOptions) -> Void) {
        guard let job = jobs.first(where: { $0.id == id }), job.isEditable else { return }
        var options = job.options
        body(&options)
        guard options != job.options else { return }
        job.options = options
        renew(job)
    }

    /// Something else is wanted of it now: ready to be converted again.
    private func renew(_ job: ConversionJob) {
        job.state = .ready
        job.progress = ConversionProgress()
        job.estimate = nil
        job.wasEstimated = false
        job.wasChanged = true
        if estimating?.job == job.id { stopEstimating() }
        estimateNext()
    }

    // MARK: - Estimates

    /// One file after the other, and only while nothing is being converted: an estimate encodes a few seconds of the file.
    private func estimateNext() {
        guard !isShuttingDown, estimating == nil, !isWorking,
              let job = jobs.first(where: { $0.state == .ready && $0.fits && !$0.wasEstimated }), let info = job.info else { return }
        let converter = Converter(ConversionRequest(source: job.source, info: info, settings: job.settings, options: job.options), tools: tools, temporaryFiles: temporaryFiles)
        let task = Task {
            // Someone moving a slider asks for something else ten times a second.
            if job.wasChanged { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            let bytes = try? await converter.estimatedBytes()
            guard !Task.isCancelled else { return }
            job.estimate = bytes
            job.wasEstimated = true
            estimating = nil
            estimateNext()
        }
        estimating = (job.id, task)
    }

    private func stopEstimating() {
        estimating?.task.cancel()
        estimating = nil
    }

    // MARK: - Running

    /// Everything ready, in the order of the list.
    public func start() { start(Set(startable.map(\.id))) }

    public func start(_ ids: Set<UUID>) {
        if !isWorking { batch = [] }
        stopEstimating()
        for job in jobs where ids.contains(job.id) && job.canStart {
            job.state = .waiting
            batch.insert(job.id)
        }
        isPaused = false
        startWaiting()
    }

    /// Once more, whatever came of it before.
    public func retry(_ ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) && job.isEditable { renew(job) }
        start(ids)
    }

    public func pause() {
        isPaused = true
        for job in jobs where job.state == .running {
            job.converter?.pause()
            job.state = .paused
        }
    }

    public func resume() {
        isPaused = false
        for job in jobs where job.state == .paused {
            job.converter?.resume()
            job.state = .running
        }
        startWaiting()
    }

    public func cancel(_ ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) {
            if job.state == .waiting { job.state = .ready } else if job.isActive { stop(job) }
        }
        if !isWorking { isPaused = false }
        startWaiting()
        estimateNext()
    }

    public func cancelAll() { cancel(Set(jobs.map(\.id))) }

    private func stop(_ job: ConversionJob) {
        guard job.isActive else { return }
        job.state = .cancelled
        job.task?.cancel()
    }

    /// Stops everything and waits until every ffmpeg has ended and its unfinished file is gone, for quitting.
    public func shutDown() async {
        let tasks = jobs.compactMap(\.task) + (estimating.map { [$0.task] } ?? [])
        isShuttingDown = true
        stopEstimating()
        cancelAll()
        for task in tasks { await task.value }
        isShuttingDown = false
    }

    private func startWaiting() {
        guard !isPaused else { return }
        // Counted once: with a thousand files in the list this runs every time one of them is done.
        let active = jobs.filter(\.isActive)
        var heavyIsFree = !active.contains(where: \.isHeavy)
        var lightLeft = lightLimit - active.count { !$0.isHeavy }
        for job in jobs where job.state == .waiting {
            if !heavyIsFree, lightLeft <= 0 { return }
            if job.isHeavy {
                if heavyIsFree { run(job); heavyIsFree = false }
            } else if lightLeft > 0 {
                run(job); lightLeft -= 1
            }
        }
    }

    private func run(_ job: ConversionJob) {
        guard let info = job.info else { return }
        job.state = .running
        job.progress = ConversionProgress()
        job.log = Converter.Log()
        let converter = Converter(
            ConversionRequest(source: job.source, info: info, settings: job.settings, options: job.options, folder: folder),
            tools: tools, temporaryFiles: temporaryFiles
        ) { [weak job] progress in
            Task { @MainActor in if job?.isActive == true { job?.progress = progress } }
        }
        job.converter = converter
        job.task = Task {
            let state: ConversionJob.State
            do { state = .done(try await converter.run()) } catch { state = .failed(error as? ConversionFailure ?? .encoder(message: error.localizedDescription)) }
            job.log = converter.currentLog
            job.converter = nil
            job.task = nil
            // Cancelled meanwhile: it already says so, unless it was finished just before.
            if job.isActive { job.state = state } else if case .done = state { job.state = state }
            startWaiting()
            if !isWorking {
                onFinished?()
                estimateNext()
            }
        }
    }

    // MARK: - All of it

    /// Before and after of every file whose new size is known or can be told, for the two bars above the list.
    public var totals: (before: Int64, after: Int64, count: Int) {
        jobs.reduce(into: (0, 0, 0)) { totals, job in
            guard let info = job.info, let after = job.expectedBytes else { return }
            totals.before += info.fileSize
            totals.after += after
            totals.count += 1
        }
    }

    /// Of what was asked for since nothing was running: how many files there are and how many are through, well or not.
    public var batchCounts: (finished: Int, all: Int) {
        let asked = jobs.filter { batch.contains($0.id) && $0.state != .ready && $0.state != .cancelled }
        return (asked.count { !$0.isActive && $0.state != .waiting }, asked.count)
    }

    /// Of the batch: how far along, by the work in each file.
    public var overall: (fraction: Double, secondsLeft: Double?, running: Int, waiting: Int) {
        let asked = jobs.filter { $0.isActive || $0.state == .waiting }
        let done = jobs.filter { job in if case .done = job.state { batch.contains(job.id) } else { false } }
        let finished = done.reduce(0) { $0 + $1.work } + asked.reduce(0) { $0 + ($1.isActive ? $1.work * $1.progress.fraction : 0) }
        let total = (asked + done).reduce(0) { $0 + $1.work }
        let running = asked.filter(\.isActive)
        let left = running.compactMap(\.progress.secondsLeft).max()
        let waiting = asked.filter { $0.state == .waiting && $0.isHeavy }.reduce(0) { $0 + $1.work }
        // What waits is taken to go as fast as what runs, work for work.
        let film = running.first(where: \.isHeavy)
        let pace = film.flatMap { film in film.progress.secondsLeft.flatMap { $0 > 0 ? film.work * (1 - film.progress.fraction) / $0 : nil } }
        let seconds = waiting == 0 ? left : left.flatMap { left in pace.flatMap { $0 > 0 ? left + waiting / $0 : nil } }
        return (total > 0 ? finished / total : 0, seconds, running.count, asked.count - running.count)
    }
}
