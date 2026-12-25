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
    var selection: Set<UUID> = []
    /// Where a Shift-click reaches from.
    @ObservationIgnored private var anchor: UUID?
    /// A file being dragged out of the list or to another place in it.
    @ObservationIgnored var dragged: ConversionJob?

    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var intake: Task<Void, Never>?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let presets: PresetStore

    @ObservationIgnored let store: QueueStore

    init(settings: SettingsStore = .shared, presets: PresetStore = .shared, tools: MediaTools = AppPaths.tools, temporaryFiles: URL = AppPaths.temporaryFiles, saved: URL = AppPaths.queue) {
        self.settings = settings
        self.presets = presets
        let list = TemporaryFiles(list: temporaryFiles)
        // Left by a crash: first what still writes, then what was written; the list holds only files this app made.
        tools.endOrphans()
        list.removeLeftovers()
        queue = ConversionQueue(tools: tools, temporaryFiles: list)
        store = QueueStore(file: saved, queue: queue)
        queue.presetName = { presets.preset($0)?.title }
        queue.onFinished = { [weak self] in self?.finished() }
        queue.onStartedByItself = { [weak self] in self?.updateActivity() }
    }

    // MARK: - Files

    func add(_ dropped: [URL]) {
        // A finished file let go over its own window.
        if let dragged, case .done(let result) = dragged.state, dropped.contains(where: { $0.standardizedFileURL == result.file.standardizedFileURL }) { return }
        useSettings()
        // One after the other, so that the list has the order they came in: reading a large folder takes a while.
        intake = Task { [before = intake] in
            await before?.value
            let files = await Task.detached { FileIntake.files(from: dropped) }.value
            let added = queue.add(files)
            if selection.isEmpty, let first = added.first { selection = [first.id] }
        }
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
    func convert(_ files: [URL], preset: Preset? = nil, folder: URL? = nil, origin: ConversionJob.Origin) -> [ConversionJob] {
        useSettings()
        return queue.add(files, preset: preset, folder: folder, origin: origin)
    }

    /// Converts the files and gives the new ones, in the same order. For Shortcuts, which takes them from there: they leave the list again.
    func results(of files: [URL], preset: Preset?, in folder: URL) async throws -> [URL] {
        let jobs = convert(files, preset: preset, folder: folder, origin: .shortcut)
        defer { remove(Set(jobs.map(\.id))) }
        while jobs.contains(where: { !$0.hasEnded }) { try await Task.sleep(for: .milliseconds(200)) }
        return try jobs.map { job in
            switch job.state {
            case .done(let result): return result.file
            case .failed(let failure), .unusable(let failure): throw IntentFailure.file(name: job.name, reason: Words.reason(failure))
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
        for kind in MediaKind.allCases { queue.presets[kind] = preset(for: kind) }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    var selected: [ConversionJob] { queue.jobs.filter { selection.contains($0.id) } }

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

    /// The files the settings beside the list are about: the chosen ones of the kind of the first, that can be changed now.
    var edited: [ConversionJob] {
        let chosen = selected.filter { $0.info != nil }
        guard let kind = chosen.first?.info?.kind else { return [] }
        return chosen.filter { $0.info?.kind == kind }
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

    /// One file for each part of it.
    func divide(_ id: UUID, into parts: [TimeRangeCut]) {
        let divided = queue.divide(id, into: parts)
        if !divided.isEmpty { selection = Set(divided.map(\.id)) }
    }

    // MARK: - Presets

    func preset(for kind: MediaKind) -> Preset {
        presets.preset(settings.settings.presetIDs[kind.rawValue]) ?? .initial(for: kind)
    }

    func setPreset(_ preset: Preset, for kind: MediaKind) {
        settings.settings.presetIDs[kind.rawValue] = preset.id
    }

    // MARK: - Running

    func start(_ ids: Set<UUID>? = nil) {
        useSettings()
        if let ids { queue.start(ids) } else { queue.start() }
        updateActivity()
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
        if queue.jobs.contains(where: { if case .failed = $0.state { $0.origin == .quickAction } else { false } }), !AppPaths.isTestHost { WindowPresenter.show(.failed) }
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
