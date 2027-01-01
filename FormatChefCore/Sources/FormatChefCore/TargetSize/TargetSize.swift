import Foundation

/// Fits a file under a size. The Mac's own encoder has a floor: below a certain bit rate it writes the
/// same number of bits whatever it is asked for, so a small target needs a smaller picture, not a lower rate.
public enum TargetSize {
    /// The short sides tried after the original's own, largest first.
    static let steps = [1080, 720, 540, 360, 240]
    /// Below this the picture is not worth having.
    static let leastBitRate = 40_000
    /// About what a track of subtitles takes.
    static let subtitleBitRate = 250

    /// What each second may take, split between sound and picture. Nil when the target is too small for any picture.
    public static func budget(bytes: Int64, duration: Double, hasAudio: Bool, audioKilobits: Int, subtitles: Int = 0, codec: VideoCodec) -> (video: Int, audioKilobits: Int)? {
        guard bytes > 0, duration > 0 else { return nil }
        let total = Double(bytes) * 8 / duration
        // HEVC runs over what it was asked for a little more often than H.264.
        let usable = total * (codec == .hevc ? 0.95 : 0.97) - Double(subtitles * subtitleBitRate)
        // The sound gives way first: at most a sixth of what there is, in steps that still sound like something.
        let audio = !hasAudio ? 0 : [audioKilobits, 128, 96, 64, 48, 32].first { $0 <= audioKilobits && Double($0) * 1000 <= usable / 6 } ?? 32
        let video = Int(usable) - audio * 1000
        return video >= leastBitRate ? (video, audio) : nil
    }

    /// The pictures to try for that bit rate, the best first; `nil` stands for the original size.
    public static func candidates(size: PixelSize, maxShortSide: Int?, frameRate: Double, videoBitRate: Int, codec: VideoCodec) -> [Int?] {
        let full = min(size.shortSide, maxShortSide ?? .max)
        let sizes: [Int?] = [maxShortSide.map { min($0, size.shortSide) }] + steps.filter { $0 < full }
        let fitting = sizes.filter { shortSide in
            let picture = CommandPlanner.outputSize(of: size, maxShortSide: shortSide)
            return Double(videoBitRate) / (Double(picture.pixels) * frameRate) >= leastBitsPerPixel(codec)
        }
        return fitting.isEmpty ? [sizes.last!] : fitting
    }

    /// SVT-AV1 has no floor and still looks fair with fewer bits.
    static func leastBitsPerPixel(_ codec: VideoCodec) -> Double {
        switch codec { case .av1: 0.008; case .vp9: 0.012; default: 0.016 }
    }

    /// Where the samples are taken: inside the file, away from titles and credits.
    public static func samplePoints(duration: Double, count: Int = 3, length: Double = 2) -> [Double] {
        guard duration > Double(count) * length * 2 else { return [0] }
        return (1...count).map { duration * Double($0) / Double(count + 1) - length / 2 }
    }
}
