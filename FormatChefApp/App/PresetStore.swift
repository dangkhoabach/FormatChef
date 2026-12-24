import FormatChefCore
import Foundation
import Observation

/// The user's own presets, in `presets.json`.
@MainActor
@Observable
final class PresetStore {
    static let shared = PresetStore(file: AppPaths.presets)

    private let file: URL
    private(set) var own: [Preset]
    /// `presets.json` is there and can't be read: nothing is written over it, or the presets in it would be lost.
    private(set) var isLocked = false

    init(file: URL) {
        self.file = file
        do {
            own = try PresetFile.decoded(from: Data(contentsOf: file)).presets
        } catch {
            own = []
            isLocked = FileManager.default.fileExists(atPath: file.path)
        }
    }

    func preset(_ id: String?) -> Preset? {
        id.flatMap { id in own.first { $0.id == id } ?? Preset.builtIn(id) }
    }

    /// Built-in ones first, of the kinds that fit the file.
    func fitting(_ info: MediaInfo) -> [Preset] {
        (Preset.builtIn + own).filter { $0.settings.format.accepts(info) }
    }

    @discardableResult
    func add(name: String, settings: ConversionSettings) -> Preset {
        let preset = Preset(name: freeName(name), settings: settings)
        own.append(preset)
        save()
        return preset
    }

    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = own.firstIndex(where: { $0.id == id }), own[index].name != name else { return }
        own[index].name = freeName(name)
        save()
    }

    func remove(_ id: String) {
        own.removeAll { $0.id == id }
        save()
    }

    /// Adds the presets of an exported file and says how many there were. One that is already here, unchanged, isn't added again.
    @discardableResult
    func importPresets(from file: URL) throws -> Int {
        let new = try PresetFile.decoded(from: Data(contentsOf: file)).presets
            .filter { preset in !own.contains { $0.name == preset.name && $0.settings == preset.settings } }
        // New identifiers: a file from elsewhere must not take the place of a preset with the same one.
        own += new.map { Preset(name: freeName($0.name), settings: $0.settings) }
        save()
        return new.count
    }

    func export(_ presets: [Preset], to file: URL) throws {
        try PresetFile(presets: presets).encoded().write(to: file, options: .atomic)
    }

    private func freeName(_ wanted: String) -> String {
        let taken = Set(own.map(\.name))
        guard taken.contains(wanted) else { return wanted }
        return (2...).lazy.map { "\(wanted) \($0)" }.first { !taken.contains($0) }!
    }

    private func save() {
        guard !isLocked else { return }
        try? PresetFile(presets: own).encoded().write(to: file, options: .atomic)
    }
}
