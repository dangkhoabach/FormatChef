import AppIntents
import FormatChefCore
import Foundation

/// The other action in the Shortcuts app: many pictures, one film.
struct MakeVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Video from Pictures"
    static let description = IntentDescription("Makes one video, GIF or other moving picture from many pictures and hands it on. The pictures stay as they are.")

    @Parameter(title: "Pictures", description: "Pictures, or a folder of them.", supportedTypeIdentifiers: ["public.image", "public.folder"])
    var pictures: [IntentFile]

    @Parameter(title: "Preset", description: "Without one, the video gets the preset new videos get in FormatChef.", optionsProvider: FilmPresetOptions())
    var preset: PresetEntity?

    @Parameter(title: "Pictures per Second", description: "With 0.5 each picture stays for two seconds.", default: 30, inclusiveRange: (0.01, 60))
    var picturesPerSecond: Double

    @Parameter(title: "Order", description: "If one of them doesn't say when it was taken, they all go by name.", default: .name)
    var order: PictureOrder

    static var parameterSummary: some ParameterSummary {
        Summary("Make a video from \(\.$pictures) with \(\.$preset)") {
            \.$picturesPerSecond
            \.$order
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        // The next action gets the film from here; macOS empties the folder in time.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shortcuts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var chosen: Preset?
        if let preset {
            guard let known = PresetStore.shared.preset(preset.id) else { throw IntentFailure.presetIsGone }
            guard known.settings.makesFilms else { throw IntentFailure.presetMakesNoFilm }
            chosen = known
        }
        var settings = SequenceSettings()
        settings.speed = .picturesPerSecond(picturesPerSecond)
        if order == .dateTaken { settings.order = .dateTaken }
        let pictures = pictures, keepsOrder = order == .given
        // Writing down what came without a file takes a while when it is many.
        let files = try await Task.detached { try Self.files(of: pictures, in: folder.appendingPathComponent("Video", isDirectory: true), keepsOrder: keepsOrder) }.value
        return .result(value: IntentFile(fileURL: try await QueueController.shared.film(from: files, preset: chosen, settings: settings, in: folder)))
    }

    /// Pictures from the web or from Photos have no file yet. They all go into one folder, whose name the film gets where theirs have nothing in common.
    static func files(of pictures: [IntentFile], in folder: URL, keepsOrder: Bool) throws -> [URL] {
        var taken: Set<String> = []
        let files = try pictures.map { picture in
            if let file = picture.fileURL { return file }
            let whole = (picture.filename as NSString).lastPathComponent as NSString, name = whole.deletingPathExtension
            let fileExtension = whole.pathExtension.isEmpty ? picture.type?.preferredFilenameExtension ?? "" : whole.pathExtension
            var free = "\(name).\(fileExtension)", number = 1
            // Two albums may both have an IMG_0001.
            while !taken.insert(free.lowercased()).inserted { number += 1; free = "\(name) \(number).\(fileExtension)" }
            let file = folder.appendingPathComponent(free)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try autoreleasepool { try picture.data.write(to: file) }
            return file
        }
        // By their own names: in Shortcuts each may lie in a folder of its own.
        return keepsOrder ? files : files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

enum PictureOrder: String, AppEnum {
    case name, dateTaken
    /// The action before may have sorted them.
    case given

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Order")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.name: "Name", .dateTaken: "Date taken", .given: "As they come"]
}

/// Only the presets that can make a film from pictures.
struct FilmPresetOptions: DynamicOptionsProvider {
    @MainActor
    func results() async throws -> [PresetEntity] { (Preset.builtIn + PresetStore.shared.own).filter(\.settings.makesFilms).map(PresetEntity.init) }
}
