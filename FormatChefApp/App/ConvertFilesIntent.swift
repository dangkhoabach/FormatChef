import AppIntents
import FormatChefCore
import Foundation
import UniformTypeIdentifiers

/// The action in the Shortcuts app. It runs in FormatChef, which macOS opens first when it isn't running, and shows in its list.
struct ConvertFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert Files"
    static let description = IntentDescription("Converts videos, sound and pictures with a preset of FormatChef and hands on the new files. Pictures taken out of a video come one by one.")

    @Parameter(title: "Files", supportedTypeIdentifiers: ["public.audiovisual-content", "public.audio", "public.image"])
    var files: [IntentFile]

    @Parameter(title: "Preset", description: "Without one, each file gets the preset new files of its kind get in FormatChef.")
    var preset: PresetEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Convert \(\.$files) with \(\.$preset)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        // The next action gets the files from here; macOS empties the folder in time.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shortcuts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sources = try files.map { file in
            if let url = file.fileURL { return url }
            let copy = folder.appendingPathComponent("Original-\(UUID().uuidString)", isDirectory: true).appendingPathComponent(file.filename)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: copy)
            return copy
        }
        var chosen: Preset?
        if let preset {
            guard let known = PresetStore.shared.preset(preset.id) else { throw IntentFailure.presetIsGone }
            chosen = known
        }
        let results = try await QueueController.shared.results(of: sources, preset: chosen, in: folder)
        return .result(value: results.map { IntentFile(fileURL: $0) })
    }
}

/// A preset, built in or the user's own, to choose in Shortcuts.
struct PresetEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Preset")
    static let defaultQuery = PresetQuery()

    let id: String
    let name: String
    let summary: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(summary)") }

    @MainActor
    init(_ preset: Preset) {
        id = preset.id
        name = preset.title
        summary = Words.summary(preset.settings)
    }
}

struct PresetQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [PresetEntity] { identifiers.compactMap { PresetStore.shared.preset($0).map(PresetEntity.init) } }

    @MainActor
    func suggestedEntities() async throws -> [PresetEntity] { (Preset.builtIn + PresetStore.shared.own).map(PresetEntity.init) }

    @MainActor
    func entities(matching text: String) async throws -> [PresetEntity] {
        try await suggestedEntities().filter { $0.name.localizedStandardContains(text) || $0.summary.localizedStandardContains(text) }
    }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case presetIsGone
    case presetMakesNoFilm
    case noPictures
    /// In the words of the list.
    case file(name: String, reason: String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .presetIsGone: "This preset is no longer in FormatChef. Choose another one."
        case .presetMakesNoFilm: "This preset can't make a video from pictures. Choose another one."
        case .noPictures: "There is no picture here that can be read."
        case .file(let name, let reason): "\(name): \(reason)"
        }
    }
}
