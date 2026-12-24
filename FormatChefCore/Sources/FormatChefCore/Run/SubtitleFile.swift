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
        // Foundation's guess, told which encodings are likely; Latin letters where even that fails.
        var converted: NSString?
        let hints: [StringEncodingDetectionOptionsKey: Any] = [
            .suggestedEncodingsKey: [String.Encoding.windowsCP1258.rawValue, String.Encoding.windowsCP1252.rawValue], .allowLossyKey: false,
        ]
        NSString.stringEncoding(for: data, encodingOptions: hints, convertedString: &converted, usedLossyConversion: nil)
        return converted.map { $0 as String } ?? String(decoding: data, as: UTF8.self)
    }
}

extension String.Encoding {
    /// Vietnamese on Windows before Unicode.
    static let windowsCP1258 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsVietnamese.rawValue)))
}
