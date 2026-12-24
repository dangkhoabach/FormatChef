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

    init(settings: SettingsStore = .shared, presets: PresetStore = .shared, tools: MediaTools = AppPaths.tools, temporaryFiles: URL = AppPaths.temporaryFiles) {
        self.settings = settings
        self.presets = presets
        let list = TemporaryFiles(list: temporaryFiles)
        // Left by a crash: first what still writes, then what was written; the list holds only files this app made.
        tools.endOrphans()
        list.removeLeftovers()
        queue = ConversionQueue(tools: tools, temporaryFiles: list)
        queue.onFinished = { [weak self] in self?.finished() }
    }

    // MARK: - Files

    func add(_ dropped: [URL]) {
        // A finished file let go over its own window.
        if let dragged, case .done(let result) = dragged.state, dropped.contains(where: { $0.standardizedFileURL == result.file.standardizedFileURL }) { return }
        for kind in MediaKind.allCases { queue.presets[kind] = preset(for: kind) }
        // One after the other, so that the list has the order they came in: reading a large folder takes a while.
        intake = Task { [before = intake] in
            await before?.value
            let files = await Task.detached { FileIntake.files(from: dropped) }.value
            let added = queue.add(files)
            if selection.isEmpty, let first = added.first { selection = [first.id] }
        }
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

    // MARK: - Presets

    func preset(for kind: MediaKind) -> Preset {
        presets.preset(settings.settings.presetIDs[kind.rawValue]) ?? .initial(for: kind)
    }

    func setPreset(_ preset: Preset, for kind: MediaKind) {
        settings.settings.presetIDs[kind.rawValue] = preset.id
    }

    // MARK: - Running

    func start(_ ids: Set<UUID>? = nil) {
        queue.folder = settings.folder
        if let ids { queue.start(ids) } else { queue.start() }
        updateActivity()
    }

    func retry(_ ids: Set<UUID>) {
        queue.folder = settings.folder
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
