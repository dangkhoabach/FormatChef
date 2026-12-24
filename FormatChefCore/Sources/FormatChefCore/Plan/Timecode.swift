import Foundation

/// A moment in a film as people write it: `01:12.40`, `1:02:40`.
public enum Timecode {
    /// Hundredths are left out with `isRough`.
    public static func text(_ seconds: Double, isRough: Bool = false) -> String {
        let hundredths = Int((max(0, seconds) * (isRough ? 1 : 100)).rounded(isRough ? .down : .toNearestOrAwayFromZero)) * (isRough ? 100 : 1)
        let whole = hundredths / 100, hours = whole / 3600
        let posix = Locale(identifier: "en_US_POSIX")
        let clock = hours > 0
            ? String(format: "%d:%02d:%02d", locale: posix, hours, whole / 60 % 60, whole % 60)
            : String(format: "%02d:%02d", locale: posix, whole / 60, whole % 60)
        return isRough ? clock : clock + String(format: ".%02d", locale: posix, hundredths % 100)
    }

    /// Reads `90`, `1:30`, `1:02:40.5`, with a comma too; nil when it is none of them.
    public static func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } }),
              parts.dropLast().allSatisfy({ !$0.contains(".") }) else { return nil }
        let values = parts.compactMap { Double($0) }
        guard values.count == parts.count, values.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return values.reduce(0) { $0 * 60 + $1 }
    }
}
