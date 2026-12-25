import AppKit
import FormatChefCore
import Observation

struct WatchedFolder: Codable, Equatable, Identifiable {
    var id = UUID()
    var path: String
    /// Nil gives each file the preset new files of its kind get.
    var presetID: String?
    /// Where the new files go.
    var output: String
    var isOn = true
    /// Files that were there from the start, or have been seen to.
    var known: [String: FileStamp] = [:]

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

/// Folders whose new files are converted as they come in, for as long as FormatChef runs; what came in meanwhile is found at the next launch.
@MainActor
@Observable
final class WatchedFolders {
    static let shared = WatchedFolders(file: AppPaths.watchedFolders, controller: .shared, presets: .shared)

    enum Refusal: Error, Equatable {
        case alreadyWatched
        /// New files would be taken for files to convert, over and over.
        case holdsNewFiles
        case unreadable
    }

    private(set) var folders: [WatchedFolder]
    /// Not there just now: on a disk that was taken out, for one.
    private(set) var missing: Set<UUID> = []

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let controller: QueueController
    @ObservationIgnored private let presets: PresetStore
    /// Between two looks at a file that may still be growing.
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var pending: [UUID: [String: FileStamp]] = [:]
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var looksAgain = false
    @ObservationIgnored private var isStarted = false

    init(file: URL, controller: QueueController, presets: PresetStore, pause: Duration = .seconds(2)) {
        self.file = file
        self.controller = controller
        self.presets = presets
        self.pause = pause
        folders = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([WatchedFolder].self, from: $0) } ?? []
    }

    /// For the launch.
    func start() {
        isStarted = true
        let center = NSWorkspace.shared.notificationCenter
        // A disk that comes and goes takes its folders along.
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.watch() } }
        }
        watch()
    }

    private func watch() {
        guard isStarted else { return }
        watcher = FolderWatcher(paths: folders.filter(\.isOn).map(\.path)) { [weak self] in self?.look() }
        look()
    }

    // MARK: - The folders

    /// What is in the folder already is left alone.
    func add(_ url: URL) throws(Refusal) {
        let path = Self.path(url)
        guard !folders.contains(where: { Self.isSame($0.path, path) }) else { throw .alreadyWatched }
        guard !folders.contains(where: { Self.isSame($0.output, path) }) else { throw .holdsNewFiles }
        guard let known = FolderListing.files(in: url) else { throw .unreadable }
        let output = (path as NSString).appendingPathComponent(String(localized: "Converted", bundle: AppLocale.bundle))
        folders.append(WatchedFolder(path: path, output: output, known: known))
        saveAndWatch()
    }

    func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }
        pending[id] = nil
        missing.remove(id)
        saveAndWatch()
    }

    func setPreset(_ presetID: String?, of id: UUID) { change(id) { $0.presetID = presetID } }

    func setOutput(_ url: URL, of id: UUID) throws(Refusal) {
        let path = Self.path(url)
        guard !folders.contains(where: { Self.isSame($0.path, path) }) else { throw .holdsNewFiles }
        change(id) { $0.output = path }
    }

    /// Turned on again, it starts from what is there now.
    func setOn(_ isOn: Bool, _ id: UUID) {
        change(id) {
            $0.isOn = isOn
            if isOn { $0.known = FolderListing.files(in: $0.url) ?? $0.known }
        }
    }

    /// The preset was deleted: nothing is converted until another one is chosen.
    func lacksPreset(_ folder: WatchedFolder) -> Bool { folder.presetID != nil && presets.preset(folder.presetID) == nil }

    private func change(_ id: UUID, _ body: (inout WatchedFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        body(&folders[index])
        saveAndWatch()
    }

    private func saveAndWatch() {
        save()
        watch()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(folders).write(to: file, options: .atomic)
    }

    private static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
    /// Most disks of a Mac don't tell capitals from small letters.
    private static func isSame(_ one: String, _ other: String) -> Bool { one.compare(other, options: .caseInsensitive) == .orderedSame }

    // MARK: - Looking for new files

    /// Looks into every folder, and again as long as there are files that may still be growing.
    func look() {
        looksAgain = true
        guard isStarted, scan == nil else { return }
        scan = Task { [weak self] in
            while let self, looksAgain, !Task.isCancelled {
                looksAgain = false
                for folder in folders where folder.isOn { await look(into: folder.id) }
                if !pending.values.allSatisfy(\.isEmpty) {
                    try? await Task.sleep(for: pause)
                    looksAgain = true
                }
            }
            self?.scan = nil
        }
    }

    private func look(into id: UUID) async {
        guard let url = folders.first(where: { $0.id == id })?.url else { return }
        let files = await Task.detached { FolderListing.files(in: url) }.value
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].isOn else { return }
        guard let files else {
            pending[id] = nil
            missing.insert(id)
            return
        }
        missing.remove(id)
        guard !lacksPreset(folders[index]) else { return }
        var known = folders[index].known, waiting = pending[id] ?? [:]
        let names = FolderListing.settled(files, known: &known, pending: &waiting)
        pending[id] = waiting
        guard known != folders[index].known else { return }
        folders[index].known = known
        save()
        let folder = folders[index]
        let new = names.map(folder.url.appendingPathComponent).filter { !controller.made($0) }
        guard !new.isEmpty else { return }
        let output = URL(fileURLWithPath: folder.output, isDirectory: true)
        // Where that fails the file in the list says so.
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        controller.convert(new, preset: folder.presetID.flatMap(presets.preset), folder: output, origin: .watchedFolder)
    }
}
