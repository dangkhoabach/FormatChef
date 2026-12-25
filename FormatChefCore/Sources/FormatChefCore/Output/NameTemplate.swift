import Foundation

/// How new files are named: text with places in it, such as `{name} {size}`, that are filled in for each file.
public struct NameTemplate: Hashable, Sendable {
    public enum Place: String, CaseIterable, Sendable {
        /// The name of the original without its extension; several cut parts are counted in it.
        case name
        /// The day the original was made, as Finder shows it.
        case created
        /// The day and the time of the conversion.
        case date, time
        case preset
        /// "MP4", "JPEG XL".
        case format
        /// "H264", "AV1"; of a sound, its format.
        case codec
        /// "1920x1080"; nothing for sound.
        case size
        /// Counts the files converted together, from 01.
        case number

        public var text: String { "{\(rawValue)}" }
    }

    /// The name of the original, as it is.
    public static let standard = NameTemplate("{name}")

    public var text: String

    public init(_ text: String) { self.text = text }

    /// The name of a new file, without its extension: always one that can be written, and never a hidden one.
    public func baseName(_ values: [Place: String]) -> String {
        var name = "", rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            name += Self.writable(rest[..<open])
            rest = rest[open...]
            guard let close = rest.firstIndex(of: "}") else { break }
            let place = Place(rawValue: String(rest[rest.index(after: open)..<close]))
            // The original's name was a file's name already.
            name += place == .name ? values[.name] ?? "" : Self.writable(place.map { values[$0] ?? "" } ?? String(rest[...close]))
            rest = rest[rest.index(after: close)...]
        }
        name += Self.writable(rest)
        guard text != Self.standard.text else { return Self.shortened(name) }

        // What a place without a value leaves behind: "Song - " and "Song  2".
        name = name.replacing(/\(\s*\)|\[\s*\]/, with: "").replacing(/\s+/, with: " ").replacing(/([-_·,]) (?:[-_·,] )+/) { "\($0.1) " }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " -_·,"))
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty ? values[.name].map(Self.shortened) ?? "FormatChef" : Self.shortened(name)
    }

    /// Without what separates folders, here and in Finder, and without line breaks.
    private static func writable(_ text: some StringProtocol) -> String {
        String(text.map { "/:\\".contains($0) ? "-" : $0.isNewline || $0 == "\0" ? " " : $0 })
    }

    /// A name may have 255 bytes; some are left for the extension and a number.
    private static func shortened(_ name: String) -> String {
        guard name.utf8.count > 240 else { return name }
        var short = name
        while short.utf8.count > 240 { short.removeLast() }
        return short
    }
}
