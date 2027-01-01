import Foundation

/// Which Mac it runs on. Apple silicon's H.264 and HEVC encoder takes a quality; Intel's only a bit rate.
public enum EncoderChip: Sendable {
    case appleSilicon, intel

    /// The app and its ffmpeg are always built for the same chip.
    public static var current: EncoderChip {
        #if arch(arm64)
        .appleSilicon
        #else
        .intel
        #endif
    }
}

/// The encoder settings behind the four steps of `VideoQuality`.
enum EncoderTable {
    /// VideoToolbox's `-q:v`. At 66, H.264 of three films scored a VMAF of 93 to 98.
    static func videoToolboxQuality(_ quality: VideoQuality) -> Int {
        switch quality { case .low: 55; case .standard: 66; case .high: 72; case .best: 80 }
    }

    /// SVT-AV1's `-crf`: lower is better.
    static func av1(_ quality: VideoQuality) -> Int {
        switch quality { case .low: 42; case .standard: 35; case .high: 28; case .best: 22 }
    }

    /// libvpx's `-crf` for VP9: lower is better.
    static func vp9(_ quality: VideoQuality) -> Int {
        switch quality { case .low: 40; case .standard: 33; case .high: 28; case .best: 22 }
    }

    /// ffmpeg's `-q:v` for MPEG-4, 2 to 31: lower is better.
    static func mpeg4(_ quality: VideoQuality) -> Int {
        switch quality { case .low: 8; case .standard: 4; case .high: 3; case .best: 2 }
    }

    /// Vorbis takes a quality, which fits any number of channels and any sample rate; a bit rate it refuses where it doesn't fit.
    /// Kilobits a second of stereo at 44.1 kHz, and the step that comes to them.
    static func vorbis(_ kilobits: Int) -> String {
        let steps: [(Double, Double)] = [(64, 0), (80, 1), (96, 2), (112, 3), (128, 4), (160, 5), (192, 6), (224, 7), (256, 8), (320, 9), (500, 10)]
        let wanted = min(500, max(64, Double(kilobits)))
        guard let above = steps.firstIndex(where: { $0.0 >= wanted }), above > 0 else { return "0" }
        let (low, high) = (steps[above - 1], steps[above])
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), low.1 + (wanted - low.0) / (high.0 - low.0))
    }

    /// ProRes profiles: Proxy, LT, 422 and 422 HQ.
    static func proRes(_ quality: VideoQuality) -> Int {
        switch quality { case .low: 0; case .standard: 2; case .high: 2; case .best: 3 }
    }

    /// ffmpeg's `-q:v` for JPEG, 2 to 31 and lower is better, that looks like ImageIO's quality from 1 to 100.
    static func jpeg(_ quality: Int) -> Int {
        let quality = Double(min(100, max(1, quality)))
        return min(31, max(2, Int((10 * (quality < 50 ? 50 / quality : 2 - quality / 50)).rounded())))
    }

    /// Bits a second for Intel Macs, in place of a quality: so many bits for each pixel of each frame.
    /// Larger pictures need fewer bits per pixel, hence the power.
    static func bitRate(_ quality: VideoQuality, codec: VideoCodec, size: PixelSize, frameRate: Double) -> Int {
        let at1080p30: Double = switch quality { case .low: 3_500; case .standard: 6_000; case .high: 9_000; case .best: 16_000 }
        let scale = pow(Double(size.pixels) / (1920 * 1080), 0.8) * pow(max(frameRate, 1) / 30, 0.7)
        let kilobits = at1080p30 * scale * (codec == .hevc ? 0.7 : 1)
        return max(200, Int(kilobits.rounded()))
    }
}
