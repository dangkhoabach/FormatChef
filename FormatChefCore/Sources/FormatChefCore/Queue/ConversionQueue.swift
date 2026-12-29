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

    /// Who put it in the list.
    public enum Origin: String, Codable, Sendable {
        case user
        /// Finder's Quick Action: starts by itself.
        case quickAction
        /// A watched folder: starts by itself, and is left out when its preset is for something else.
        case watchedFolder
        /// The Shortcuts app, which waits for the result and takes it away.
        case shortcut
    }

    public nonisolated let id = UUID()
    /// Of joined files, the first.
    public internal(set) var source: URL
    public internal(set) var origin: Origin
    /// Where its new file goes, when not where the others go.
    public let folder: URL?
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
    /// Its settings are chosen already, and don't follow from what kind of file it turns out to be.
    @ObservationIgnored var hasSettings = false
    /// Which of the files converted together it is.
    @ObservationIgnored var number = 1

    init(source: URL, preset: Preset, origin: Origin = .user, folder: URL? = nil) {
        self.source = source
        self.origin = origin
        self.folder = folder
        presetID = preset.id
        settings = preset.settings
    }

    /// "Beach.mov", or "Beach + 2" for three files made into one.
    public var name: String { isJoined ? ConversionRequest.name(of: source, options: options) : source.lastPathComponent }
    public var isJoined: Bool { !options.joined.isEmpty }

    /// Settings may change while nothing is being written with them.
    public var isEditable: Bool {
        switch state { case .ready, .done, .failed, .cancelled: true; default: false }
    }

    /// What the original weighs; of a file that was divided, only its share.
    public var originalBytes: Int64? {
        guard let info else { return nil }
        guard options.partNumber != nil, let kept = options.keptDuration, let whole = info.duration, whole > 0 else { return info.fileSize }
        return Int64(Double(info.fileSize) * min(1, kept / whole))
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
    /// Nothing more comes of it unless somebody asks.
    public var hasEnded: Bool {
        switch state { case .reading, .waiting, .running, .paused: false; default: true }
    }

    /// Whether Convert would take it.
    public var canStart: Bool { state == .ready && fits }

    /// Whether the file can become what the settings ask for.
    public var fits: Bool {
        // Files that differ can't go into one as they are, and neither can parts that start anywhere.
        if isJoined || options.parts != nil, settings.format.family == .video, settings.video.codec == .copy { return false }
        if isJoined, settings.takesFrames { return false }
        return info.map(settings.accepts) ?? false
    }

    /// Encoding a picture that moves keeps the whole encoder busy: two at once take as long as one after the other.
    var isHeavy: Bool {
        guard let info else { return false }
        switch settings.format.family {
        case .animation: return true
        case .video: return !CommandPlanner.keepsVideo(info, settings: settings, options: options)
        case .image: return settings.takesFrames
        case .audio: return false
        }
    }

    /// How much there is to do, in seconds of 1080p film at 30 pictures a second: a 4K film takes as long as
    /// several smaller ones. Rough, and only ever compared with other files on the same Mac.
    var work: Double {
        guard isHeavy, let info, let video = info.video else { return 1 }
        let seconds = options.keptDuration ?? info.duration ?? 1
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
    /// How new files are named.
    public var nameTemplate = NameTemplate.standard
    /// What a preset is called, for names with that in them.
    @ObservationIgnored public var presetName: (String) -> String? = { Preset.builtIn($0)?.name }
    /// Called when the last file asked for is done.
    @ObservationIgnored public var onFinished: (() -> Void)?
    /// Called when a file has started without anybody asking just now.
    @ObservationIgnored public var onStartedByItself: (() -> Void)?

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

    /// Adds files; one already waiting in the list is not added twice. Without a preset each gets the one of its kind.
    @discardableResult
    public func add(_ files: [URL], preset: Preset? = nil, folder: URL? = nil, origin: ConversionJob.Origin = .user) -> [ConversionJob] {
        let listed = Set(jobs.filter { job in
            switch job.state { case .done, .failed, .cancelled: false; default: !job.isJoined && job.options.partNumber == nil }
        }.map(\.source.standardizedFileURL))
        if origin == .quickAction { startListed(Set(files.map(\.standardizedFileURL))) }
        var seen = origin == .shortcut ? [] : listed
        let added = files.map(\.standardizedFileURL).filter { seen.insert($0).inserted }.map { file in
            let job = ConversionJob(source: file, preset: preset ?? presets[.video] ?? .initial(for: .video), origin: origin, folder: folder)
            job.hasSettings = preset != nil
            return job
        }
        jobs += added
        read(added)
        return added
    }

    /// Asked for in Finder while they were waiting in the list already: they start as they are set there.
    private func startListed(_ files: Set<URL>) {
        let asked = jobs.filter { files.contains($0.source.standardizedFileURL) && !$0.isJoined && ($0.state == .reading || $0.canStart) }
        // Those still being read start when that is done.
        for job in asked { job.origin = .quickAction }
        guard asked.contains(where: \.canStart), !isShuttingDown else { return }
        enqueue(Set(asked.map(\.id)))
        onStartedByItself?()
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
            job.info = info
            if !job.hasSettings {
                let preset = presets[info.kind] ?? .initial(for: info.kind)
                job.presetID = preset.id
                job.settings = preset.settings
                job.hasSettings = true
            }
            job.state = .ready
            if job.origin == .watchedFolder, !job.fits { return remove([job.id]) }
            if job.origin != .user, job.canStart, !isShuttingDown {
                // What was paused stays paused, and this waits with it.
                enqueue([job.id])
                onStartedByItself?()
            } else {
                estimateNext()
            }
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

    // MARK: - Several files as one

    /// Whether those files can be made into one: at least two, all films or all sound, and not being converted.
    public func canJoin(_ ids: Set<UUID>) -> Bool {
        let chosen = jobs.filter { ids.contains($0.id) }
        let kinds = Set(chosen.map { $0.info?.kind })
        return chosen.count > 1 && (kinds == [.video] || kinds == [.audio]) && chosen.allSatisfy { $0.isEditable && ($0.info?.duration ?? 0) > 0 }
    }

    /// Puts one file in place of several, in the order of the list. Each goes in as it was cut and cropped; the settings are those of the first.
    @discardableResult
    public func join(_ ids: Set<UUID>) -> ConversionJob? {
        guard canJoin(ids), let place = jobs.firstIndex(where: { ids.contains($0.id) }) else { return nil }
        let chosen = jobs.filter { ids.contains($0.id) }, first = chosen[0]
        let joined = ConversionJob(source: first.source, preset: Preset(id: first.presetID ?? "", name: "", settings: first.settings), folder: first.folder)
        joined.presetID = first.presetID
        encodeInstead(joined)
        joined.hasSettings = true
        put(chosen.flatMap { job -> [JoinedPart] in
            guard let info = job.info, !job.isJoined else { return job.options.joined }
            let cuts: [TimeRangeCut?] = job.options.parts ?? [job.options.cut]
            return cuts.map { JoinedPart(source: job.source, info: info, cut: $0, crop: job.options.crop) }
        }, into: joined)
        joined.state = .ready
        jobs.insert(joined, at: place)
        remove(ids)
        return joined
    }

    /// The files again, each by itself.
    @discardableResult
    public func separate(_ id: UUID) -> [ConversionJob] {
        guard let place = jobs.firstIndex(where: { $0.id == id }), jobs[place].isJoined, jobs[place].isEditable else { return [] }
        let joined = jobs[place]
        let parts = joined.options.joined.map { part in
            let job = ConversionJob(source: part.source, preset: Preset(id: "", name: "", settings: joined.settings), folder: joined.folder)
            job.presetID = joined.presetID
            job.hasSettings = true
            job.info = part.info
            job.options.cut = part.cut
            job.options.crop = part.crop
            job.state = .ready
            return job
        }
        jobs.insert(contentsOf: parts, at: place)
        remove([id])
        return parts
    }

    /// One place earlier among the joined files.
    public func movePartUp(_ position: Int, of id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), job.isEditable, job.options.joined.indices.contains(position), position > 0 else { return }
        var parts = job.options.joined
        parts.swapAt(position, position - 1)
        put(parts, into: job)
        renew(job)
    }

    // MARK: - Several parts of a file

    /// Several parts of the file become the new one, in the order they have in it.
    public func assemble(_ id: UUID, from parts: [TimeRangeCut]) {
        guard parts.count > 1, let job = jobs.first(where: { $0.id == id }), job.isEditable, !job.isJoined else { return }
        job.options.cut = nil
        job.options.parts = parts
        // A track can't be taken apart with the film; drawn on the picture its text is there all the same.
        if case .track = job.options.subtitles?.mode { job.options.subtitles?.mode = .burned(SubtitleStyle()) }
        encodeInstead(job)
        renew(job)
    }

    /// Puts one file for each part in place of the file, all with its settings.
    @discardableResult
    public func divide(_ id: UUID, into parts: [TimeRangeCut]) -> [ConversionJob] {
        guard let place = jobs.firstIndex(where: { $0.id == id }), jobs[place].isEditable, !jobs[place].isJoined, !parts.isEmpty else { return [] }
        let whole = jobs[place]
        let divided = parts.enumerated().map { number, cut in
            let job = ConversionJob(source: whole.source, preset: Preset(id: "", name: "", settings: whole.settings), folder: whole.folder)
            job.presetID = whole.presetID
            job.hasSettings = true
            job.info = whole.info
            job.options = whole.options
            job.options.parts = nil
            job.options.cut = cut
            job.options.partNumber = number + 1
            job.state = .ready
            return job
        }
        jobs.insert(contentsOf: divided, at: place)
        remove([id])
        return divided
    }

    /// What is put together has to be encoded: the first preset, where the picture was to be left as it is.
    private func encodeInstead(_ job: ConversionJob) {
        guard job.settings.format.family == .video, job.settings.video.codec == .copy else { return }
        job.settings = Preset.initial(for: .video).settings
        job.presetID = Preset.initial(for: .video).id
    }

    private func put(_ parts: [JoinedPart], into job: ConversionJob) {
        job.options.joined = parts
        job.source = parts[0].source
        job.info = .joined(parts)
    }

    // MARK: - From one launch to the next

    /// What there still is to do, for the next launch: all but what is done and what never could be.
    public var unfinished: [SavedJob] {
        jobs.compactMap { job in
            guard job.origin != .shortcut else { return nil }
            var origin = ConversionJob.Origin.user
            switch job.state {
            case .done: return nil
            case .unusable(let failure) where failure != .sourceMissing: return nil
            // What started by itself does so again; what somebody stopped or what went wrong doesn't.
            case .reading, .waiting, .running, .paused: origin = job.origin
            default: break
            }
            return SavedJob(source: job.source, presetID: job.presetID, settings: job.hasSettings ? job.settings : nil, options: job.options, origin: origin, folder: job.folder)
        }
    }

    public func restore(_ saved: [SavedJob]) {
        let restored = saved.map { saved in
            let job = ConversionJob(source: saved.source, preset: Preset(id: "", name: "", settings: saved.settings ?? Preset.initial(for: .video).settings), origin: saved.origin, folder: saved.folder)
            job.presetID = saved.presetID
            job.hasSettings = saved.settings != nil
            job.options = saved.options
            if job.isJoined {
                // Read when they were joined.
                job.info = .joined(job.options.joined)
                job.state = .ready
            }
            return job
        }
        jobs += restored
        read(restored.filter { !$0.isJoined })
        estimateNext()
    }

    // MARK: - Settings

    public func apply(_ preset: Preset, to ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) && job.isEditable {
            guard let info = job.info, preset.settings.accepts(info) else { continue }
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
        isPaused = false
        enqueue(ids)
    }

    private func enqueue(_ ids: Set<UUID>) {
        if !isWorking { batch = [] }
        stopEstimating()
        for job in jobs where ids.contains(job.id) && job.canStart {
            job.state = .waiting
            batch.insert(job.id)
            job.number = batch.count
        }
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
            ConversionRequest(source: job.source, info: info, settings: job.settings, options: job.options, folder: job.folder ?? folder,
                              naming: .init(template: nameTemplate, preset: job.presetID.flatMap(presetName) ?? "", number: job.number)),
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
            guard let before = job.originalBytes, let after = job.expectedBytes else { return }
            totals.before += before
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

/// A file of the list as it is written down between two launches.
public struct SavedJob: Hashable, Codable, Sendable {
    public var source: URL
    public var presetID: String?
    /// Nil for a file that nobody has looked at yet.
    public var settings: ConversionSettings?
    public var options: FileOptions
    public var origin: ConversionJob.Origin
    public var folder: URL?
}
