import Foundation

/// How much taking pictures out of a film will write, told before it is done.
public struct FrameEstimate: Hashable, Sendable {
    /// Nil when only going through the whole film can tell, as for its scenes.
    public var files: Int?
    public var bytes: Int64?

    public init(files: Int?, bytes: Int64?) {
        self.files = files
        self.bytes = bytes
    }

    /// Nobody writes more than that without having been asked.
    public static let mostFiles = 5_000
    public static let mostBytes: Int64 = 5_000_000_000

    public var isLarge: Bool { files ?? 0 > Self.mostFiles || bytes ?? 0 > Self.mostBytes }
}

extension FramesPlanner {
    /// Moments spread evenly over what is taken of the film, for pictures to try.
    static func samplePoints(_ count: Int, duration: Double, options: FileOptions) -> [Double] {
        let parts = parts(options) ?? [0..<duration], all = parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        return (0..<count).map { number in
            var left = all * (Double(number) + 0.5) / Double(count)
            for part in parts {
                let length = part.upperBound - part.lowerBound
                if left < length { return part.lowerBound + left }
                left -= length
            }
            return parts[0].lowerBound
        }
    }
}
