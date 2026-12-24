import Foundation

/// The user's presets on disk and in the files they are exported to: JSON with a version, so a
/// later FormatChef can read what an earlier one wrote.
public struct PresetFile: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var presets: [Preset]

    public init(presets: [Preset]) {
        version = Self.currentVersion
        self.presets = presets
    }

    public enum ReadError: Error, Equatable {
        /// Written by a newer FormatChef.
        case newerVersion
        case notPresets
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> PresetFile {
        struct Header: Decodable { var version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw ReadError.notPresets }
        guard header.version <= currentVersion else { throw ReadError.newerVersion }
        guard let file = try? JSONDecoder().decode(PresetFile.self, from: data) else { throw ReadError.notPresets }
        return file
    }
}
