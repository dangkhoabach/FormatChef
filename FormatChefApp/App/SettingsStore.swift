import FormatChefCore
import Foundation
import Observation

/// What the app remembers, apart from the presets. A field an older version wrote differently or not at all takes its default.
struct AppSettings: Codable, Equatable {
    static let currentVersion = 1

    var version = currentVersion
    /// The preset new files of each kind get, by `MediaKind.rawValue`.
    var presetIDs: [String: String] = [:]
    /// Where new files go; nil puts each beside its original.
    var folder: String?
    /// How new files are named; nil for the name of the original.
    var nameTemplate: String?
    /// Says so when everything asked for is done.
    var notifies = false
    /// New files get the days of their originals.
    var keepsDates = false
    /// Files from Finder's Quick Action and from the menu bar icon: asks what they should become, or takes the preset of their kind.
    var asksFirst = true

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? values.decode(Int.self, forKey: .version)) ?? Self.currentVersion
        presetIDs = (try? values.decode([String: String].self, forKey: .presetIDs)) ?? [:]
        folder = try? values.decode(String.self, forKey: .folder)
        nameTemplate = try? values.decode(String.self, forKey: .nameTemplate)
        notifies = (try? values.decode(Bool.self, forKey: .notifies)) ?? false
        keepsDates = (try? values.decode(Bool.self, forKey: .keepsDates)) ?? false
        asksFirst = (try? values.decode(Bool.self, forKey: .asksFirst)) ?? true
    }
}

@MainActor
@Observable
final class SettingsStore {
    static let shared = SettingsStore(file: AppPaths.settings)

    private let file: URL
    /// Saved on every change: it is a few lines.
    var settings: AppSettings {
        didSet { if settings != oldValue { save() } }
    }

    /// The last save failed: shown on the Settings page, since a choice that is forgotten at the next start looks like a fault of its own.
    private(set) var saveFailed = false

    init(file: URL) {
        self.file = file
        settings = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(settings).write(to: file, options: .atomic)
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }

    /// The chosen folder while it is there: on a disk that was taken out, files go beside their originals again.
    var folder: URL? {
        guard let path = settings.folder else { return nil }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }
}
