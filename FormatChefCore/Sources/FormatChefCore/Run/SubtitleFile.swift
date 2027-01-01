import Foundation

/// Subtitle files come in whatever encoding their author's computer used; ffmpeg wants UTF-8.
public enum SubtitleFile {
    public static let extensions = ["srt", "ass", "ssa", "vtt"]

    static func utf8Copy(of file: URL, at target: URL) throws {
        guard let data = try? Data(contentsOf: file) else { throw ConversionFailure.sourceMissing }
        try Data(text(from: data).utf8).write(to: target)
    }

    static func text(from data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text }
        if isVietnamese(data), let text = String(data: data, encoding: .windowsCP1258) { return text.precomposedStringWithCanonicalMapping }
        // Foundation's guess, told which encodings are likely; Latin letters where even that fails.
        var converted: NSString?
        let hints: [StringEncodingDetectionOptionsKey: Any] = [
            .suggestedEncodingsKey: [String.Encoding.windowsCP1258.rawValue, String.Encoding.windowsCP1252.rawValue], .allowLossyKey: false,
        ]
        NSString.stringEncoding(for: data, encodingOptions: hints, convertedString: &converted, usedLossyConversion: nil)
        return converted.map { ($0 as String).precomposedStringWithCanonicalMapping } ?? String(decoding: data, as: UTF8.self)
    }

    /// Vietnamese of Windows writes most tones as a mark of its own behind the vowel. In the West the same bytes are the letters ì, ò, Ì, Ò and Þ,
    /// which seldom follow a vowel, and never together with đ, ư, ơ or ă. Foundation takes a short file for Western.
    static func isVietnamese(_ data: Data) -> Bool {
        let tones: Set<UInt8> = [0xCC, 0xEC, 0xD2, 0xDE, 0xF2], letters: Set<UInt8> = [0xC3, 0xE3, 0xD0, 0xF0, 0xD5, 0xF5, 0xDD, 0xFD]
        let vowels = Set("aeiouyAEIOUY".utf8).union([0xC2, 0xE2, 0xCA, 0xEA, 0xD4, 0xF4, 0xC3, 0xE3, 0xD5, 0xF5, 0xDD, 0xFD])
        var toned = 0, own = 0, before: UInt8 = 0
        for byte in data {
            if tones.contains(byte) {
                // A tone has to lie on a vowel.
                guard vowels.contains(before) else { return false }
                toned += 1
            } else if letters.contains(byte) {
                own += 1
            }
            before = byte
        }
        return toned > 0 && own > 0 || toned > 2
    }
}

extension String.Encoding {
    /// Vietnamese on Windows before Unicode.
    static let windowsCP1258 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsVietnamese.rawValue)))
}
