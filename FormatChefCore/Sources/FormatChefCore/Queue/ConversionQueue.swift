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
    public internal(set) var info: MediaInfo? { didSet { changed?() } }
    public internal(set) var state: State = .reading {
        didSet {
            isUnderWay = switch state { case .running, .paused: true; default: false }
            isWaiting = state == .waiting
            changed?()
        }
    }
    public internal(set) var progress = ConversionProgress() { didSet { changed?() } }
    public internal(set) var log = Converter.Log()
    /// Which preset the settings came from; nil once they were changed by hand.
    public internal(set) var presetID: String?
    public internal(set) var settings: ConversionSettings { didSet { changed?() } }
    public internal(set) var options = FileOptions() { didSet { changed?() } }
    /// About what the new file will weigh, before it is made; nil until it is known, or when there is no telling.
    public internal(set) var estimate: Int64? { didSet { changed?() } }
    /// Of pictures taken out of a film: how many there will be and how large, once it is known.
    public internal(set) var frames: FrameEstimate? { didSet { changed?() } }
    /// What the disk they go to had left when that was found out.
    public internal(set) var freeBytes: Int64? { didSet { changed?() } }
    /// Whether it is a film to be made from many pictures.
    public let isSequence: Bool
    /// What the pictures are called together and how many there are, while they are still being looked at.
    public internal(set) var found: (name: String, count: Int)?

    /// The folder or files a film is to be made from, until it is known what is in them.
    @ObservationIgnored var chosen: [URL]?
    /// Somebody has seen how many pictures will be written, and agreed.
    @ObservationIgnored var isConfirmed = false
    @ObservationIgnored var wasEstimated = false
    @ObservationIgnored var wasChanged = false
    @ObservationIgnored var converter: Converter?
    @ObservationIgnored var task: Task<Void, Never>?
    /// Its settings are chosen already, and don't follow from what kind of file it turns out to be.
    @ObservationIgnored var hasSettings = false
    /// Which of the files converted together it is.
    @ObservationIgnored var number = 1
    /// `isActive`, and the state of waiting, by themselves: the queue asks them of every file each time one is done. Nothing that is drawn may use them.
    @ObservationIgnored private(set) var isUnderWay = false
    @ObservationIgnored private(set) var isWaiting = false
    /// Tells the queue it is in to count again.
    @ObservationIgnored var changed: (() -> Void)?

    init(source: URL, preset: Preset, origin: Origin = .user, folder: URL? = nil, isSequence: Bool = false) {
        self.source = source
        self.isSequence = isSequence
        self.origin = origin
        self.folder = folder
        presetID = preset.id
        settings = preset.settings
    }

    /// "Beach.mov", "Beach + 2" for three files made into one, or what the folder of the pictures is called.
    public var name: String {
        if isSequence { return options.sequence?.pictures.name ?? found?.name ?? source.lastPathComponent }
        return isJoined ? ConversionRequest.name(of: source, options: options) : source.lastPathComponent
    }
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
    public var canStart: Bool { state == .ready && fits && !lacksRoom }

    /// Whether the pictures taken out of it would be more than the disk has room for.
    public var lacksRoom: Bool {
        guard settings.takesFrames, let bytes = frames?.bytes, let freeBytes else { return false }
        return bytes > freeBytes
    }

    /// Whether it would write so much that somebody has to agree first.
    public var needsConfirmation: Bool { settings.takesFrames && frames?.isLarge == true && !isConfirmed }

    /// How many pictures it is made from, or how many will be taken out of it as far as that is known.
    public var pictureCount: Int? {
        if isSequence { return info?.pictureCount ?? found?.count }
        guard settings.takesFrames, let info else { return nil }
        return frames?.files ?? FramesPlanner.count(info, settings: settings, options: options)
    }

    /// Whether the file can become what the settings ask for.
    public var fits: Bool { takes(settings) }

    public func takes(_ settings: ConversionSettings) -> Bool {
        // Files that differ can't go into one as they are, and neither can parts that start anywhere.
        if isJoined || options.parts != nil, settings.format.family == .video, settings.video.codec == .copy { return false }
        if isJoined || isSequence, settings.takesFrames { return false }
        // Neither can a track of subtitles be joined or put together from parts.
        if isJoined || options.parts != nil, settings.format.family == .subtitles { return false }
        // One picture that stands still: it makes a film, or only the sound goes out.
        if options.still != nil { return settings.format.family == .audio || settings.format.family == .video && settings.makesFilms }
        return info.map(settings.accepts) ?? false
    }

    /// Encoding a picture that moves keeps the whole encoder busy: two at once take as long as one after the other.
    var isHeavy: Bool {
        guard let info else { return false }
        switch settings.format.family {
        case .animation: return true
        case .video: return !CommandPlanner.keepsVideo(info, settings: settings, options: options)
        case .image: return settings.takesFrames
        case .audio, .subtitles: return false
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
        case .h264, .hevc, .mpeg4, .copy: 1.0
        }
        return max(0.1, seconds * pixels / (1920 * 1080) * frameRate / 30 * encoder)
    }
}

/// The list of files and what runs when: one video at a time, sound and pictures side by side.
@MainActor
@Observable
public final class ConversionQueue {
    public private(set) var jobs: [ConversionJob] = [] {
        didSet {
            for job in jobs where job.changed == nil { job.changed = { [weak self] in self?.countSoon() } }
            countSoon()
        }
    }
    /// All of it counted, for whatever shows figures about the whole list.
    public private(set) var sum = QueueSum()
    /// Nothing new starts and what runs is stopped where it is.
    public private(set) var isPaused = false
    /// The preset new files of each kind get.
    public var presets: [MediaKind: Preset] = [:]
    /// Where results go; nil puts each beside its original.
    public var folder: URL?
    /// How new files are named.
    public var nameTemplate = NameTemplate.standard
    /// New files get the days of their originals.
    public var keepsDates = false
    /// What a preset is called, for names with that in them.
    @ObservationIgnored public var presetName: (String) -> String? = { Preset.builtIn($0)?.name }
    /// Called when the last file asked for is done.
    @ObservationIgnored public var onFinished: (() -> Void)?
    /// Called when a file has started without anybody asking just now.
    @ObservationIgnored public var onStartedByItself: (() -> Void)?
    /// Called after something in the list has changed: at once in a short list, a few times a second in a very long one.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Called when a file turned out to write more pictures than anybody should without having been asked. It is ready again and waits.
    @ObservationIgnored public var onNeedsConfirmation: ((ConversionJob) -> Void)?

    @ObservationIgnored private let tools: MediaTools
    @ObservationIgnored private let temporaryFiles: TemporaryFiles
    /// Which pictures its films are made from.
    @ObservationIgnored private let lists: SequenceLists
    @ObservationIgnored private let lightLimit: Int
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored private var willCount = false
    @ObservationIgnored private var estimating: (job: UUID, task: Task<Void, Never>)?
    /// What was asked for since nothing was running: what the overall progress counts.
    private var batch: Set<UUID> = []

    public init(tools: MediaTools, temporaryFiles: TemporaryFiles, lists: SequenceLists, lightLimit: Int = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) {
        self.tools = tools
        self.temporaryFiles = temporaryFiles
        self.lists = lists
        self.lightLimit = lightLimit
    }

    /// Counting ten thousand files takes a while, and when they are read or started all of them change one after the other.
    private func countSoon() {
        guard jobs.count > 100 else { return count() }
        guard !willCount else { return }
        willCount = true
        Task {
            try? await Task.sleep(for: .milliseconds(min(500, jobs.count / 40)))
            willCount = false
            count()
        }
    }

    private func count() {
        let sum = QueueSum(jobs, batch: batch)
        if sum != self.sum { self.sum = sum }
        onChange?()
    }

    // MARK: - The list

    public var isWorking: Bool { jobs.contains { $0.isUnderWay || $0.isWaiting } }
    public var startable: [ConversionJob] { jobs.filter(\.canStart) }

    /// Adds files; one already waiting in the list is not added twice. Without a preset each gets the one of its kind.
    /// With a picture to show, each file of sound becomes a film. Those Finder's Quick Action found in the list already are among what is returned.
    /// `areStandardized`: their addresses are `standardizedFileURL`s already. For ten thousand files that is worth doing off the main thread.
    /// `subtitleTrack`: which of their subtitles go into a file of their own, by ffmpeg's number of the stream.
    @discardableResult
    public func add(
        _ files: [URL], preset: Preset? = nil, folder: URL? = nil, origin: ConversionJob.Origin = .user, still: StillPicture? = nil, subtitleTrack: Int? = nil, areStandardized: Bool = false
    ) -> [ConversionJob] {
        let files = areStandardized ? files : files.map(\.standardizedFileURL)
        let listed = Set(jobs.filter { job in
            switch job.state { case .done, .failed, .cancelled: false; default: !job.isJoined && !job.isSequence && job.options.partNumber == nil }
        }.map(\.source))
        let started = origin == .quickAction && still == nil ? startListed(Set(files), preset) : []
        var seen = origin == .shortcut || still != nil ? [] : listed
        let added = files.filter { seen.insert($0).inserted }.map { file in
            let job = ConversionJob(source: file, preset: preset ?? presets[.video] ?? .initial(for: .video), origin: origin, folder: folder)
            job.hasSettings = preset != nil
            job.options.still = still
            job.options.subtitleTrack = subtitleTrack
            return job
        }
        jobs += added
        read(added)
        return started + added
    }

    // MARK: - Many pictures as one film

    /// Whether a film can be made from those files: at least two, and all of them pictures.
    public func canMakeFilm(of ids: Set<UUID>) -> Bool {
        guard ids.count > 1 else { return false }
        let chosen = jobs.filter { ids.contains($0.id) }
        return chosen.count > 1 && chosen.allSatisfy { $0.info?.kind == .image && $0.isEditable }
    }

    /// The same from files already in the list, whose place it takes.
    @discardableResult
    public func makeFilm(of ids: Set<UUID>) -> ConversionJob? {
        guard canMakeFilm(of: ids) else { return nil }
        return makeFilm(from: jobs.filter { ids.contains($0.id) }.map(\.source), inPlaceOf: ids)
    }

    /// One film from all pictures in those folders, or from those files. It is in the list at once, and says how many there are as soon as they are counted.
    /// `keepsOrder`: they follow each other as they were chosen, not by their names.
    @discardableResult
    public func makeFilm(
        from chosen: [URL], inPlaceOf ids: Set<UUID> = [], preset: Preset? = nil, settings: SequenceSettings = SequenceSettings(), keepsOrder: Bool = false, folder: URL? = nil,
        origin: ConversionJob.Origin = .user
    ) -> ConversionJob? {
        guard let first = chosen.first else { return nil }
        let job = ConversionJob(source: first.standardizedFileURL, preset: preset ?? presets[.video] ?? .initial(for: .video), origin: origin, folder: folder, isSequence: true)
        job.chosen = chosen
        jobs.insert(job, at: jobs.firstIndex { ids.contains($0.id) } ?? jobs.count)
        lookThrough(job, chosen, inPlaceOf: ids, preset: preset, settings: settings, keepsOrder: keepsOrder)
        return job
    }

    /// Until it is known which pictures a film is made from, or that there are none.
    public func whenRead(_ job: ConversionJob) async { await job.task?.value }

    private func lookThrough(
        _ job: ConversionJob, _ chosen: [URL], inPlaceOf ids: Set<UUID> = [], preset: Preset? = nil, settings: SequenceSettings = SequenceSettings(), keepsOrder: Bool = false
    ) {
        let lists = lists
        job.task = Task {
            defer { job.task = nil }
            let listing = await Task.detached(priority: .userInitiated) { SequenceScanner.list(chosen, keepsOrder: keepsOrder) }.value
            guard !Task.isCancelled else { return }
            job.source = listing.source
            job.found = (listing.name, listing.count)
            guard listing.count > 1 else { return job.state = .unusable(.tooFewPictures(listing.count)) }
            if !ids.isEmpty { remove(ids) }

            let pictures = await Self.read(listing, into: lists)
            guard !Task.isCancelled else {
                if let pictures { lists.remove(pictures.id) }
                return
            }
            guard let pictures else { return job.state = .unusable(.tooFewPictures(0)) }
            put(SequenceOptions(pictures: pictures, settings: settings), into: job)
            job.chosen = nil
            if !job.hasSettings {
                give(preset ?? presets[.video] ?? .initial(for: .video), to: job)
                if preset == nil, !job.fits { give(.initial(for: .video), to: job) }
                job.hasSettings = true
            }
            makeReady(job)
        }
    }

    private nonisolated static func read(_ listing: SequenceScanner.Listing, into lists: SequenceLists) async -> PictureSequence? {
        guard let (pictures, list) = try? await SequenceScanner.read(listing), (try? lists.write(list, for: pictures.id)) != nil else { return nil }
        return pictures
    }

    private func put(_ sequence: SequenceOptions, into job: ConversionJob) {
        job.options.sequence = sequence
        job.info = .sequence(sequence)
    }

    private func give(_ preset: Preset, to job: ConversionJob) {
        job.presetID = preset.id
        job.settings = preset.settings
        // Pictures are far larger than films: hardly anything plays one of 24 megapixels.
        if job.isSequence || job.options.still != nil, job.settings.video.maxShortSide == nil, job.info?.video?.size.shortSide ?? 0 > ConversionSettings.shortSideOf4K { job.settings.video.maxShortSide = ConversionSettings.shortSideOf4K }
    }

    /// The pictures of a film again, each by itself.
    @discardableResult
    public func separatePictures(_ id: UUID) async -> [ConversionJob] {
        guard let job = jobs.first(where: { $0.id == id }), job.isEditable, let sequence = job.options.sequence else { return [] }
        let lists = lists
        let files = await Task.detached(priority: .userInitiated) { lists.read(sequence.pictures.id)?.files(sequence.settings) ?? [] }.value
        guard !files.isEmpty, job.isEditable, let place = jobs.firstIndex(where: { $0.id == id }) else { return [] }
        let preset = presets[.image] ?? .initial(for: .image)
        let pictures = files.map { ConversionJob(source: $0, preset: preset, folder: job.folder) }
        jobs.insert(contentsOf: pictures, at: place)
        remove([id])
        read(pictures)
        return pictures
    }

    /// Nobody needs to know any more which pictures they were.
    private func forget(_ gone: [ConversionJob]) {
        let ids = gone.compactMap { $0.options.sequence?.pictures.id }, lists = lists
        if !ids.isEmpty { Task.detached { ids.forEach(lists.remove) } }
    }

    // MARK: - Reading files

    /// Asked for in Finder while they were waiting in the list already: they start as they are set there, or with what was chosen just now.
    private func startListed(_ files: Set<URL>, _ preset: Preset?) -> [ConversionJob] {
        let asked = jobs.filter { files.contains($0.source) && !$0.isJoined && ($0.state == .reading || $0.canStart) }
        // Those still being read start when that is done.
        for job in asked { job.origin = .quickAction }
        if let preset {
            apply(preset, to: Set(asked.map(\.id)))
            for job in asked where job.state == .reading { (job.presetID, job.settings, job.hasSettings) = (preset.id, preset.settings, true) }
        }
        guard asked.contains(where: \.canStart), !isShuttingDown else { return asked }
        enqueue(Set(asked.map(\.id)))
        onStartedByItself?()
        return asked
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
            job.info = job.options.still.map { .still($0, info) } ?? info
            if !job.hasSettings {
                let kind = job.info?.kind ?? info.kind, preset = presets[kind] ?? .initial(for: kind)
                give(preset, to: job)
                if job.options.still != nil, !job.fits || job.settings.format.family != .video { give(.initial(for: kind), to: job) }
                job.hasSettings = true
            }
            if job.origin == .watchedFolder, !job.fits { return remove([job.id]) }
            makeReady(job)
        case .failure(let failure):
            job.state = .unusable(failure)
        }
    }

    /// What nobody opened the window for starts by itself.
    private func makeReady(_ job: ConversionJob) {
        job.state = .ready
        if job.origin != .user, job.canStart, !isShuttingDown {
            // What was paused stays paused, and this waits with it.
            enqueue([job.id])
            onStartedByItself?()
        } else {
            estimateNext()
        }
    }

    public func remove(_ ids: Set<UUID>) {
        let gone = jobs.filter { ids.contains($0.id) }
        for job in gone { if job.state == .reading { job.task?.cancel() } else { stop(job) } }
        if let job = estimating?.job, ids.contains(job) { stopEstimating() }
        jobs.removeAll { ids.contains($0.id) }
        forget(gone)
        startWaiting()
        estimateNext()
    }

    public func removeFinished() {
        let gone = jobs.filter { if case .done = $0.state { true } else { false } }
        jobs.removeAll { if case .done = $0.state { true } else { false } }
        forget(gone)
    }

    /// The order is the order they run in.
    public func move(_ ids: Set<UUID>, before target: UUID?) {
        let moving = jobs.filter { ids.contains($0.id) }
        var rest = jobs.filter { !ids.contains($0.id) }
        let position = target.flatMap { target in rest.firstIndex { $0.id == target } } ?? rest.count
        rest.insert(contentsOf: moving, at: position)
        jobs = rest
    }

    // MARK: - Pictures out of a film

    /// What the folder will be called, and the first and the last picture in it; the last only once it is known how many there are.
    public func names(of job: ConversionJob, template: NameTemplate) -> (folder: String, first: String, last: String?)? {
        guard job.settings.takesFrames, let info = job.info, let video = info.video else { return nil }
        let size = ImageConverter.outputSize(of: job.options.crop?.size(in: video.size) ?? video.size, resize: job.settings.image.resize)
        let naming = ConversionRequest.Naming(template: template, preset: job.presetID.flatMap(presetName) ?? "", number: job.number)
        let folder = ConversionRequest(source: job.source, info: info, settings: job.settings, options: job.options, naming: naming)
            .baseName(size: job.settings.video.rotation % 180 == 0 ? size : PixelSize(size.height, size.width))
        let count = job.pictureCount, most = FramesPlanner.limit(info, settings: job.settings, options: job.options)
        let name = { FramesPlanner.fileName($0, folder, count: most, format: job.settings.format) }
        return (folder, name(1), count.map { name(max(1, $0)) })
    }

    // MARK: - One picture and sound as a film

    /// Whether the chosen files are one picture and nothing else but sound.
    public func canMakeStillFilm(of ids: Set<UUID>) -> Bool {
        guard ids.count > 1 else { return false }
        let chosen = jobs.filter { ids.contains($0.id) }
        return chosen.count { $0.info?.kind == .image } == 1 && chosen.allSatisfy { $0.isEditable && !$0.isJoined && ($0.info?.kind == .image || $0.info?.kind == .audio) }
    }

    /// Each file of sound becomes a film that shows the picture, which leaves the list.
    @discardableResult
    public func makeStillFilms(of ids: Set<UUID>) -> [ConversionJob] {
        guard canMakeStillFilm(of: ids), let picture = jobs.first(where: { ids.contains($0.id) && $0.info?.kind == .image }), let size = picture.info?.imageSize else { return [] }
        let films = jobs.filter { ids.contains($0.id) && $0.id != picture.id }
        for film in films { show(StillPicture(file: picture.source, size: size), with: film.id) }
        remove([picture.id])
        return films
    }

    /// Makes a film of a file of sound, or only a file of sound of that film again.
    public func show(_ still: StillPicture?, with id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), job.isEditable, !job.isJoined, !job.isSequence, var info = job.info, info.kind == .audio || job.options.still != nil else { return }
        let wasFilm = job.options.still != nil
        (info.kind, info.video) = (.audio, nil)
        job.options.still = still
        job.options.parts = nil
        job.info = still.map { .still($0, info) } ?? info
        if (still != nil) != wasFilm {
            let kind: MediaKind = still == nil ? .audio : .video, preset = presets[kind] ?? .initial(for: kind)
            give(job.takes(preset.settings) && (still == nil || preset.settings.format.family == .video) ? preset : .initial(for: kind), to: job)
        }
        renew(job)
    }

    // MARK: - Several files as one

    /// Whether those files can be made into one: at least two, all films or all sound, and not being converted.
    public func canJoin(_ ids: Set<UUID>) -> Bool {
        let chosen = jobs.filter { ids.contains($0.id) }
        let kinds = Set(chosen.map { $0.info?.kind })
        return chosen.count > 1 && (kinds == [.video] || kinds == [.audio]) && chosen.allSatisfy { $0.isEditable && !$0.isSequence && $0.options.still == nil && ($0.info?.duration ?? 0) > 0 }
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
        guard parts.count > 1, let job = jobs.first(where: { $0.id == id }), job.isEditable, !job.isJoined, !job.isSequence, job.options.still == nil else { return }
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
        guard let place = jobs.firstIndex(where: { $0.id == id }), jobs[place].isEditable, !jobs[place].isJoined, !jobs[place].isSequence, !parts.isEmpty else { return [] }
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
            return SavedJob(source: job.source, presetID: job.presetID, settings: job.hasSettings ? job.settings : nil, options: job.options, origin: origin, folder: job.folder, chosen: job.chosen)
        }
    }

    public func restore(_ saved: [SavedJob]) {
        let restored = saved.map { saved in
            let job = ConversionJob(source: saved.source, preset: Preset(id: "", name: "", settings: saved.settings ?? Preset.initial(for: .video).settings), origin: saved.origin, folder: saved.folder, isSequence: saved.chosen != nil || saved.options.sequence != nil)
            job.presetID = saved.presetID
            job.hasSettings = saved.settings != nil
            job.options = saved.options
            if job.isJoined {
                // Read when they were joined.
                job.info = .joined(job.options.joined)
                job.state = .ready
            } else if let sequence = job.options.sequence {
                put(sequence, into: job)
                job.state = lists.has(sequence.pictures.id) && FileManager.default.fileExists(atPath: job.source.path) ? .ready : .unusable(.sourceMissing)
            }
            return job
        }
        jobs += restored
        lists.keepOnly(Set(jobs.compactMap { $0.options.sequence?.pictures.id }))
        read(restored.filter { !$0.isJoined && !$0.isSequence })
        for (job, saved) in zip(restored, saved) {
            guard let chosen = saved.chosen else { continue }
            job.chosen = chosen
            lookThrough(job, chosen)
        }
        estimateNext()
    }

    // MARK: - Settings

    public func apply(_ preset: Preset, to ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) && job.isEditable {
            let isSpecial = preset.settings.takesFrames || preset.settings.format.family == .subtitles || job.options.still != nil
            guard let info = job.info, preset.settings.accepts(info), !isSpecial || job.takes(preset.settings) else { continue }
            give(preset, to: job)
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
        if let sequence = options.sequence { put(sequence, into: job) }
        renew(job)
    }

    /// Something else is wanted of it now: ready to be converted again.
    private func renew(_ job: ConversionJob) {
        job.state = .ready
        job.progress = ConversionProgress()
        job.estimate = nil
        (job.frames, job.freeBytes, job.isConfirmed) = (nil, nil, false)
        job.wasEstimated = false
        job.wasChanged = true
        if estimating?.job == job.id { stopEstimating() }
        estimateNext()
    }

    // MARK: - Estimates

    /// One file after the other, and only while nothing is being converted: an estimate encodes a few seconds of the file.
    private func estimateNext() {
        guard !isShuttingDown, estimating == nil, !isWorking,
              let job = jobs.first(where: { !$0.wasEstimated && $0.state == .ready && $0.fits }), let info = job.info else { return }
        let converter = Converter(ConversionRequest(source: job.source, info: info, settings: job.settings, options: job.options), tools: tools, temporaryFiles: temporaryFiles)
        let destination = destination(of: job)
        let task = Task {
            // Someone moving a slider asks for something else ten times a second.
            if job.wasChanged { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            if job.settings.takesFrames {
                let frames = try? await converter.estimatedFrames(), free = await Self.freeBytes(in: destination)
                guard !Task.isCancelled else { return }
                (job.frames, job.freeBytes, job.estimate) = (frames, free, frames?.bytes)
            } else {
                let bytes = try? await converter.estimatedBytes()
                guard !Task.isCancelled else { return }
                job.estimate = bytes
            }
            job.wasEstimated = true
            estimating = nil
            estimateNext()
        }
        estimating = (job.id, task)
    }

    private func destination(of job: ConversionJob) -> URL { job.folder ?? folder ?? job.source.deletingLastPathComponent() }

    private nonisolated static func freeBytes(in folder: URL) async -> Int64? { OutputPlacement.freeBytes(in: folder) }

    /// Looks again how much room there is for pictures: something may have been deleted, or they go to another disk now.
    public func measureRoom() {
        for job in jobs where job.frames != nil && job.state == .ready {
            let destination = destination(of: job)
            Task { job.freeBytes = await Self.freeBytes(in: destination) }
        }
    }

    private func stopEstimating() {
        estimating?.task.cancel()
        estimating = nil
    }

    // MARK: - Running

    /// Somebody has seen how many pictures it will write.
    public func confirm(_ id: UUID) { jobs.first { $0.id == id }?.isConfirmed = true }

    /// Everything ready, in the order of the list. What needs somebody to agree first stays as it is.
    public func start() { start(Set(startable.map(\.id))) }

    public func start(_ ids: Set<UUID>) {
        isPaused = false
        enqueue(ids)
    }

    private func enqueue(_ ids: Set<UUID>) {
        if !isWorking { batch = [] }
        stopEstimating()
        for job in jobs where ids.contains(job.id) && job.canStart && !job.needsConfirmation {
            job.state = .waiting
            batch.insert(job.id)
            job.number = batch.count
        }
        startWaiting()
    }

    /// Once more, whatever came of it before.
    public func retry(_ ids: Set<UUID>) {
        for job in jobs where ids.contains(job.id) && job.isEditable {
            let isConfirmed = job.isConfirmed
            renew(job)
            job.isConfirmed = isConfirmed
        }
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
        for job in jobs where job.state == .reading { job.task?.cancel() }
        for task in tasks { await task.value }
        isShuttingDown = false
    }

    private func startWaiting() {
        guard !isPaused else { return }
        // Counted once: with a thousand files in the list this runs every time one of them is done.
        let active = jobs.filter(\.isUnderWay)
        var heavyIsFree = !active.contains(where: \.isHeavy)
        var lightLeft = lightLimit - active.count { !$0.isHeavy }
        for job in jobs where job.isWaiting {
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
        let sequence = job.options.sequence, lists = lists
        var request = ConversionRequest(source: job.source, info: info, settings: job.settings, options: job.options, folder: job.folder ?? folder,
                              naming: .init(template: nameTemplate, preset: job.presetID.flatMap(presetName) ?? "", number: job.number),
                              pictures: sequence.flatMap { lists.read($0.pictures.id)?.files($0.settings) } ?? [], isConfirmed: job.isConfirmed)
        request.keepsDates = keepsDates
        let converter = Converter(request, tools: tools, temporaryFiles: temporaryFiles) { [weak job] progress in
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
            if case .failed(.needsConfirmation(let files, let bytes)) = job.state { ask(job, FrameEstimate(files: files, bytes: bytes)) }
            startWaiting()
            if !isWorking {
                onFinished?()
                estimateNext()
            }
        }
    }

    private func ask(_ job: ConversionJob, _ frames: FrameEstimate) {
        (job.frames, job.estimate, job.wasEstimated) = (frames, frames.bytes, true)
        job.state = .ready
        measureRoom()
        onNeedsConfirmation?(job)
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
    /// The folder or files whose pictures become one film, when nobody has looked through them yet.
    public var chosen: [URL]?
}
