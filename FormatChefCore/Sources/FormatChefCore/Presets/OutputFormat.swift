import Foundation

/// Everything FormatChef writes.
public enum OutputFormat: String, Codable, Sendable, CaseIterable {
    case mp4, mov, mkv, webm
    case mp3, m4a, alac, opus, flac, wav, aiff
    case gif, animatedWebP, apng
    case jpeg, png, heic, avif, webp, jxl, tiff

    public enum Family: String, Sendable, CaseIterable {
        case video, audio, animation, image
    }

    public var family: Family {
        switch self {
        case .mp4, .mov, .mkv, .webm: .video
        case .mp3, .m4a, .alac, .opus, .flac, .wav, .aiff: .audio
        case .gif, .animatedWebP, .apng: .animation
        case .jpeg, .png, .heic, .avif, .webp, .jxl, .tiff: .image
        }
    }

    public var fileExtension: String {
        switch self {
        case .alac: "m4a"
        case .animatedWebP: "webp"
        // Every program that knows no moving ones shows the first picture.
        case .apng: "png"
        case .jpeg: "jpg"
        default: rawValue
        }
    }

    /// As shown to people; not translated.
    public var name: String {
        switch self {
        case .m4a: "M4A (AAC)"
        case .alac: "M4A (ALAC)"
        case .opus: "Opus"
        case .animatedWebP, .webp: "WebP"
        case .webm: "WebM"
        case .jxl: "JPEG XL"
        default: rawValue.uppercased()
        }
    }

    public static func formats(_ family: Family) -> [OutputFormat] { allCases.filter { $0.family == family } }

    /// ffmpeg's name for the container.
    var muxer: String {
        switch self {
        case .mkv: "matroska"
        case .m4a, .alac: "ipod"
        case .animatedWebP: "webp"
        default: rawValue
        }
    }

    /// Whether the file can start playing before all of it has arrived, which MP4 needs a second pass for.
    var isMP4Family: Bool { [.mp4, .mov, .m4a, .alac].contains(self) }

    /// Whether what this can be made into fits a file of that kind.
    public func accepts(_ info: MediaInfo) -> Bool {
        switch family {
        case .video, .animation: info.video != nil
        case .audio: !info.audio.isEmpty
        case .image: info.kind == .image
        }
    }

    // MARK: - What each container can hold

    public var videoCodecs: [VideoCodec] {
        switch self {
        case .mp4: [.h264, .hevc, .av1, .copy]
        case .mov: [.h264, .hevc, .proRes, .copy]
        case .mkv: [.h264, .hevc, .av1, .vp9, .proRes, .copy]
        case .webm: [.av1, .vp9, .copy]
        default: []
        }
    }

    /// Whether a stream already in ffmpeg's `codec` can go in as it is and still play.
    func holdsVideo(_ codec: String) -> Bool {
        switch self {
        case .mp4: ["h264", "hevc", "av1", "mpeg4"].contains(codec)
        case .mov: ["h264", "hevc", "prores", "mpeg4", "mjpeg", "dnxhd"].contains(codec)
        case .mkv: true
        case .webm: ["vp8", "vp9", "av1"].contains(codec)
        default: false
        }
    }

    func holdsAudio(_ codec: String) -> Bool {
        switch self {
        case .mp4: ["aac", "mp3", "ac3", "eac3", "alac"].contains(codec)
        case .mov: ["aac", "mp3", "ac3", "eac3", "alac"].contains(codec) || codec.hasPrefix("pcm_s")
        case .mkv: true
        case .webm: ["opus", "vorbis"].contains(codec)
        default: false
        }
    }
}

public enum VideoCodec: String, Codable, Sendable, CaseIterable {
    case h264, hevc, av1, vp9, proRes
    /// The picture as it is, only in another container.
    case copy
}
