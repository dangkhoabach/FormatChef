import AppKit
import FormatChefCore
import Observation

/// The app's one queue, and what goes with it on this Mac: files coming in, the Mac kept awake, the notification at the end.
@MainActor
@Observable
final class QueueController {
    static let shared = QueueController()

    let queue: ConversionQueue
    /// The files chosen in the list.
    var selection: Set<UUID> = [] { didSet { look() } }
    /// What is known about them; looked up whenever something changes, not by every view for itself.
    private(set) var chosen = Chosen()
    @ObservationIgnored private var willLook = false
    /// Where a Shift-click reaches from.
    @ObservationIgnored private var anchor: UUID?
    /// A file being dragged out of the list or to another place in it.
    @ObservationIgnored var dragged: ConversionJob?
    /// The film whose many pictures somebody has to agree to, in the window that asks.
    var confirming: ConversionJob?
    @ObservationIgnored private var toConfirm: [UUID] = []
    /// One picture was chosen for a film.
    var lacksPictures = false
    /// The picture chosen for a song is none; its name.
    var cannotRead: String?

    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var intake: Task<Void, Never>?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let presets: PresetStore

    @ObservationIgnored let store: QueueStore

    init(settings: SettingsStore = .shared, presets: PresetStore = .shared, tools: MediaTools = AppPaths.tools, temporaryFiles: URL = AppPaths.temporaryFiles, saved: URL = AppPaths.queue, sequences: URL = AppPaths.sequences) {
        self.settings = settings
        self.presets = presets
        let list = TemporaryFiles(list: temporaryFiles)
        // Left by a crash: first what still writes, then what was written; the list holds only files this app made.
        tools.endOrphans()
        list.removeLeftovers()
        queue = ConversionQueue(tools: tools, temporaryFiles: list, lists: SequenceLists(folder: sequences))
        store = QueueStore(file: saved, queue: queue)
        queue.presetName = { presets.preset($0)?.title }
        queue.onChange = { [weak self] in
            self?.lookSoon()
            self?.store.saveSoon()
        }
        queue.onFinished = { [weak self] in self?.finished() }
        queue.onStartedByItself = { [weak self] in self?.updateActivity() }
        queue.onNeedsConfirmation = { [weak self] job in
            // What nobody started just now waits in the list.
            if job.origin == .user { self?.ask([job.id]) }
        }
    }

    // MARK: - Files

    func add(_ dropped: [URL]) {
        // A finished file let go over its own window.
        if let dragged, case .done(let result) = dragged.state, dropped.contains(where: { $0.standardizedFileURL == result.file.standardizedFileURL }) { return }
        useSettings()
        // One after the other, so that the list has the order they came in: reading a large folder takes a while.
        intake = Task { [before = intake] in
            await before?.value
            let files = await Task.detached { FileIntake.files(from: dropped).map(\.standardizedFileURL) }.value
            let added = queue.add(files, areStandardized: true)
            if selection.isEmpty, let first = added.first { selection = [first.id] }
        }
    }

    /// From Finder's Quick Action, or let go on the icon in the menu bar.
    func takeFromFinder(_ files: [URL], under place: NSRect? = nil) {
        guard !files.isEmpty else { return }
        if settings.settings.asksFirst { QuickPicker.shared.ask(files, under: place) } else { addFromQuickAction(files) }
    }

    func addFromQuickAction(_ files: [URL]) {
        intake = Task { [before = intake] in
            await before?.value
            let files = await Task.detached { FileIntake.files(from: files) }.value
            convert(files, origin: .quickAction)
        }
    }

    /// Files nobody opened the window for: from Finder's Quick Action, a watched folder or Shortcuts. They start by themselves.
    @discardableResult
    func convert(_ files: [URL], preset: Preset? = nil, folder: URL? = nil, origin: ConversionJob.Origin, still: StillPicture? = nil) -> [ConversionJob] {
        useSettings()
        return queue.add(files, preset: preset, folder: folder, origin: origin, still: still)
    }

    /// Converts the files and gives the new ones, in the same order; of pictures taken out of a film, each of them. For Shortcuts, which takes them from there.
    func results(of files: [URL], preset: Preset?, in folder: URL) async throws -> [URL] {
        try await results(of: convert(files, preset: preset, folder: folder, origin: .shortcut))
    }

    /// The one film made from the pictures, which follow each other as they stand there unless the settings say otherwise.
    func film(from pictures: [URL], preset: Preset?, settings: SequenceSettings, in folder: URL) async throws -> URL {
        useSettings()
        guard let film = queue.makeFilm(from: pictures, preset: preset, settings: settings, keepsOrder: true, folder: folder, origin: .shortcut) else { throw IntentFailure.noPictures }
        return try await results(of: [film])[0]
    }

    /// The same for Finder: it stays in the list, and takes the pictures in the order of their names.
    func film(from pictures: [URL]) -> ConversionJob? {
        useSettings()
        return queue.makeFilm(from: pictures, origin: .quickAction)
    }

    /// Waits for them, and takes them off the list again.
    private func results(of jobs: [ConversionJob]) async throws -> [URL] {
        let ids = Set(jobs.map(\.id))
        defer { remove(ids) }
        // One taken off the list while it was still being read never ends.
        while queue.jobs.contains(where: { ids.contains($0.id) && !$0.hasEnded }) { try await Task.sleep(for: .milliseconds(200)) }
        return try jobs.flatMap { job in
            switch job.state {
            case .done(let result) where result.pictureCount != nil:
                return try FileManager.default.contentsOfDirectory(at: result.file, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
            case .done(let result): return [result.file]
            case .failed(let failure), .unusable(let failure): throw IntentFailure.file(name: job.name, reason: Words.reason(failure))
            case .ready where job.needsConfirmation: throw IntentFailure.file(name: job.name, reason: Words.tooMany(job))
            case .ready: throw IntentFailure.file(name: job.name, reason: Words.misfit(job))
            default: throw IntentFailure.file(name: job.name, reason: Words.reason(.cancelled))
            }
        }
    }

    /// Whether the file is one that came out of the list.
    func made(_ file: URL) -> Bool {
        let path = file.resolvingSymlinksInPath().path
        return queue.jobs.contains { if case .done(let result) = $0.state { result.file.resolvingSymlinksInPath().path == path } else { false } }
    }

    private func useSettings() {
        queue.folder = settings.folder
        queue.nameTemplate = settings.settings.nameTemplate.map(NameTemplate.init) ?? .standard
        queue.keepsDates = settings.settings.keepsDates
        for kind in MediaKind.allCases { queue.presets[kind] = preset(for: kind) }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    // MARK: - Films from pictures

    func choosePictures() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.image]
        panel.message = String(localized: "Choose a folder of pictures, or the pictures themselves.", bundle: AppLocale.bundle)
        panel.prompt = String(localized: "Make Video", bundle: AppLocale.bundle)
        guard panel.runModal() == .OK else { return }
        makeFilm(from: panel.urls)
    }

    func makeFilm(from pictures: [URL]) {
        useSettings()
        follow(queue.makeFilm(from: pictures))
    }

    func makeFilm(of ids: Set<UUID>) {
        useSettings()
        follow(queue.makeFilm(of: ids))
    }

    /// Each chosen file of sound with the one chosen picture.
    func makeStillFilms(of ids: Set<UUID>) {
        useSettings()
        let films = queue.makeStillFilms(of: ids)
        if !films.isEmpty { selection = Set(films.map(\.id)) }
    }

    /// Asks for a picture to show while these files of sound play.
    func chooseStill(for ids: Set<UUID>) {
        guard let file = Self.choosePicture() else { return }
        Task {
            guard let info = try? await AppPaths.tools.inspect(file), info.kind == .image, let size = info.imageSize else { return cannotRead = file.lastPathComponent }
            useSettings()
            for id in ids { queue.show(StillPicture(file: file, size: size), with: id) }
        }
    }

    func showOwnCover(with ids: Set<UUID>) {
        useSettings()
        for job in queue.jobs where ids.contains(job.id) {
            if let size = job.info?.coverSize { queue.show(StillPicture(file: nil, size: size), with: job.id) }
        }
    }

    func showNothing(with ids: Set<UUID>) {
        useSettings()
        for id in ids { queue.show(nil, with: id) }
    }

    /// Asks for the cover of a song. What its sound already is stays as it is, where the new file can hold it.
    func chooseCover(for id: UUID) {
        guard let file = Self.choosePicture() else { return }
        setCover(.replace(file), for: id)
    }

    func setCover(_ cover: CoverChoice?, for id: UUID) {
        queue.changeOptions(id) { $0.cover = cover }
        guard cover != nil, let job = queue.jobs.first(where: { $0.id == id }), job.settings.audio.keepsSound == nil, let info = job.info,
              CommandPlanner.canKeepSound(info, settings: job.settings, options: job.options) else { return }
        queue.change([id]) { $0.audio.keepsSound = true }
    }

    private static func choosePicture() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func follow(_ film: ConversionJob?) {
        guard let film else { return }
        selection = [film.id]
        Task {
            await queue.whenRead(film)
            guard film.state == .unusable(.tooFewPictures(1)) else { return }
            remove([film.id])
            lacksPictures = true
        }
    }

    // MARK: - What is chosen in the list

    struct Chosen: Equatable {
        /// Those the settings beside the list are about: of the kind of the first, that can be changed now.
        var edited: [ConversionJob] = []
        var haveDifferentSettings = false
        var canChange = false
        var canJoin = false
        var canMakeFilm = false
        var canMakeStillFilm = false
        /// The first that has something in its log.
        var logged: ConversionJob?

        static func == (one: Self, other: Self) -> Bool {
            one.haveDifferentSettings == other.haveDifferentSettings && one.canChange == other.canChange && one.canJoin == other.canJoin && one.canMakeFilm == other.canMakeFilm && one.canMakeStillFilm == other.canMakeStillFilm
                && one.logged === other.logged && one.edited.elementsEqual(other.edited, by: ===)
        }
    }

    /// The settings beside the list follow a moment after the list itself: both at once would stop the window for longer than anybody should notice.
    private func lookSoon() {
        guard !willLook, !selection.isEmpty else { return }
        willLook = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [self] in
            willLook = false
            look()
        }
    }

    private func look() {
        var chosen = Chosen()
        if !selection.isEmpty {
            let selected = queue.jobs.filter { selection.contains($0.id) }
            if let first = selected.first(where: { $0.info != nil }), let kind = first.info?.kind {
                chosen.edited = selected.filter { $0.info?.kind == kind && $0.isSequence == first.isSequence && ($0.options.still == nil) == (first.options.still == nil) }
                chosen.haveDifferentSettings = chosen.edited.contains { $0.settings != first.settings }
            }
            chosen.canChange = chosen.edited.contains(where: \.isEditable)
            chosen.canJoin = queue.canJoin(selection)
            chosen.canMakeFilm = queue.canMakeFilm(of: selection)
            chosen.canMakeStillFilm = queue.canMakeStillFilm(of: selection)
            chosen.logged = selected.first { !$0.log.commands.isEmpty }
        }
        if chosen != self.chosen { self.chosen = chosen }
    }

    /// A click in the list: one file, with Command one more or one less, with Shift everything up to it.
    func click(_ id: UUID, in shown: [UUID], adding: Bool = false, reaching: Bool = false) {
        if reaching, let anchor, let from = shown.firstIndex(of: anchor), let to = shown.firstIndex(of: id) {
            selection = Set(shown[min(from, to)...max(from, to)])
        } else if adding {
            selection.formSymmetricDifference([id])
            anchor = id
        } else {
            selection = [id]
            anchor = id
        }
    }

    /// The arrow keys. Returns the file to scroll to.
    @discardableResult
    func step(_ by: Int, in shown: [UUID]) -> UUID? {
        guard !shown.isEmpty else { return nil }
        let current = shown.firstIndex { selection.contains($0) }
        let next = current.map { min(max($0 + by, 0), shown.count - 1) } ?? (by > 0 ? 0 : shown.count - 1)
        selection = [shown[next]]
        anchor = shown[next]
        return shown[next]
    }

    /// Gives every file of the list that can take it the same preset.
    func applyToAll(_ preset: Preset) { queue.apply(preset, to: Set(queue.jobs.map(\.id))) }

    func remove(_ ids: Set<UUID>) {
        queue.remove(ids)
        selection.subtract(ids)
        updateActivity()
    }

    func removeFinished() {
        queue.removeFinished()
        selection.formIntersection(queue.jobs.map(\.id))
    }

    // MARK: - Several files as one

    func join(_ ids: Set<UUID>) {
        if let joined = queue.join(ids) { selection = [joined.id] }
    }

    func separate(_ id: UUID) {
        let parts = queue.separate(id)
        if !parts.isEmpty { selection = Set(parts.map(\.id)) }
    }

    /// The pictures of a film again, each by itself.
    func separatePictures(_ id: UUID) {
        useSettings()
        Task {
            let pictures = await queue.separatePictures(id)
            if !pictures.isEmpty { selection = Set(pictures.map(\.id)) }
        }
    }

    /// One file for each part of it.
    func divide(_ id: UUID, into parts: [TimeRangeCut]) {
        let divided = queue.divide(id, into: parts)
        if !divided.isEmpty { selection = Set(divided.map(\.id)) }
    }

    // MARK: - Presets

    func preset(for kind: MediaKind) -> Preset { Self.usualPreset(for: kind, settings: settings, presets: presets) }

    static func usualPreset(for kind: MediaKind, settings: SettingsStore, presets: PresetStore) -> Preset {
        presets.preset(settings.settings.presetIDs[kind.rawValue]) ?? .initial(for: kind)
    }

    func setPreset(_ preset: Preset, for kind: MediaKind) {
        settings.settings.presetIDs[kind.rawValue] = preset.id
    }

    // MARK: - Running

    func start(_ ids: Set<UUID>? = nil) {
        useSettings()
        // Those start by themselves once somebody has agreed.
        let toAsk = queue.startable.filter { $0.needsConfirmation && ids?.contains($0.id) != false }.map(\.id)
        if let ids { queue.start(ids) } else { queue.start() }
        updateActivity()
        ask(toAsk)
    }

    // MARK: - Agreeing to very many pictures

    /// One after the other.
    func ask(_ ids: [UUID]) {
        toConfirm += ids.filter { !toConfirm.contains($0) && $0 != confirming?.id }
        guard confirming == nil else { return }
        // From the menu bar panel there may be no list to ask over.
        if !ids.isEmpty, !AppPaths.isTestHost, !AppNavigationState.shared.sidebarSelection.isQueue { WindowPresenter.show(.all) }
        askNext()
    }

    func askNext() {
        while confirming == nil, !toConfirm.isEmpty {
            let id = toConfirm.removeFirst()
            confirming = queue.jobs.first { $0.id == id && $0.needsConfirmation && $0.canStart }
        }
    }

    func answer(_ job: ConversionJob, writes: Bool) {
        confirming = nil
        guard writes else { return }
        queue.confirm(job.id)
        useSettings()
        queue.start([job.id])
        updateActivity()
    }

    /// Pictures go somewhere else now, or something may have been deleted meanwhile.
    func measureRoom() {
        queue.folder = settings.folder
        queue.measureRoom()
    }

    /// What the pictures taken out of a film will be called.
    func names(of job: ConversionJob) -> (folder: String, first: String, last: String?)? {
        queue.names(of: job, template: settings.settings.nameTemplate.map(NameTemplate.init) ?? .standard)
    }

    func retry(_ ids: Set<UUID>) {
        useSettings()
        queue.retry(ids)
        updateActivity()
    }

    func togglePause() {
        queue.isPaused ? queue.resume() : queue.pause()
        updateActivity()
    }

    func cancel(_ ids: Set<UUID>) {
        queue.cancel(ids)
        updateActivity()
    }

    private func finished() {
        updateActivity()
        // Nobody is looking at the window: a Quick Action that came to nothing would go unnoticed.
        if queue.jobs.contains(where: { if case .failed = $0.state { $0.origin == .quickAction && !QuickPicker.shared.isShowing($0) } else { false } }), !AppPaths.isTestHost { WindowPresenter.show(.failed) }
        guard settings.settings.notifies else { return }
        let jobs = queue.jobs
        let done = jobs.count { if case .done = $0.state { true } else { false } }
        let failed = jobs.count { if case .failed = $0.state { true } else { false } }
        guard done + failed > 0 else { return }
        Task { await NotificationManager.shared.notifyFinished(done: done, failed: failed) }
    }

    /// The Mac stays awake while something is being converted; the screen may still go dark.
    private func updateActivity() {
        let isNeeded = queue.isWorking && !queue.isPaused
        if isNeeded, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Converting files")
        } else if !isNeeded, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    var keepsAwake: Bool { activity != nil }
}
