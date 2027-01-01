import Foundation

/// Everything FormatChef writes.
public enum OutputFormat: String, Codable, Sendable, CaseIterable {
    case mp4, mov, mkv, webm, avi, ts
    case mp3, m4a, alac, opus, ogg, flac, wav, aiff, wavpack, ac3, m4r
    case gif, animatedWebP, apng
    case jpeg, png, heic, avif, webp, jxl, tiff, jp2, pdf, psd, bmp, ico, icns
    case srt, vtt, ass

    public enum Family: String, Sendable, CaseIterable {
        case video, audio, animation, image, subtitles
    }

    public var family: Family {
        switch self {
        case .mp4, .mov, .mkv, .webm, .avi, .ts: .video
        case .mp3, .m4a, .alac, .opus, .ogg, .flac, .wav, .aiff, .wavpack, .ac3, .m4r: .audio
        case .gif, .animatedWebP, .apng: .animation
        case .jpeg, .png, .heic, .avif, .webp, .jxl, .tiff, .jp2, .pdf, .psd, .bmp, .ico, .icns: .image
        case .srt, .vtt, .ass: .subtitles
        }
    }

    public var fileExtension: String {
        switch self {
        case .alac: "m4a"
        case .animatedWebP: "webp"
        // Every program that knows no moving ones shows the first picture.
        case .apng: "png"
        case .jpeg: "jpg"
        case .wavpack: "wv"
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
        case .jp2: "JPEG 2000"
        case .wavpack: "WavPack"
        default: rawValue.uppercased()
        }
    }

    public static func formats(_ family: Family) -> [OutputFormat] { allCases.filter { $0.family == family } }

    /// ffmpeg's name for the container.
    var muxer: String {
        switch self {
        case .mkv: "matroska"
        case .ts: "mpegts"
        case .m4a, .alac, .m4r: "ipod"
        case .wavpack: "wv"
        case .animatedWebP: "webp"
        case .vtt: "webvtt"
        default: rawValue
        }
    }

    /// Whether the file can start playing before all of it has arrived, which MP4 needs a second pass for.
    var isMP4Family: Bool { [.mp4, .mov, .m4a, .alac, .m4r].contains(self) }

    /// Nothing gets worse by it, so there is no quality to choose.
    public var isLossless: Bool { [.alac, .flac, .wav, .aiff, .wavpack, .png, .tiff, .psd, .bmp, .ico, .icns].contains(self) }

    /// One file with the same picture in several sizes, for programs and web pages.
    public var isIcon: Bool { self == .ico || self == .icns }

    /// Whether camera, date and place can go in.
    public var holdsPhotoDetails: Bool { family == .image && ![.pdf, .bmp, .ico, .icns].contains(self) }

    /// Whether a song's cover can go in.
    public var holdsCover: Bool { [.mp3, .m4a, .alac, .flac, .aiff].contains(self) }

    /// Whether what this can be made into fits a file of that kind.
    public func accepts(_ info: MediaInfo) -> Bool {
        switch family {
        case .video, .animation: info.video != nil
        case .audio: !info.audio.isEmpty
        case .image: info.kind == .image
        case .subtitles: info.subtitles.contains(where: \.isText)
        }
    }

    // MARK: - What each container can hold

    public var videoCodecs: [VideoCodec] {
        switch self {
        case .mp4: [.h264, .hevc, .av1, .copy]
        case .mov: [.h264, .hevc, .proRes, .copy]
        case .mkv: [.h264, .hevc, .av1, .vp9, .proRes, .copy]
        case .webm: [.av1, .vp9, .copy]
        case .avi: [.mpeg4, .copy]
        case .ts: [.h264, .hevc, .copy]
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
        case .avi: ["mpeg4", "msmpeg4v3", "mjpeg"].contains(codec)
        case .ts: ["h264", "hevc", "mpeg2video"].contains(codec)
        default: false
        }
    }

    /// Whether it can say that the picture is to be shown turned, as phones record what is held upright. Where it can't, only encoding turns it.
    var holdsTurn: Bool { self != .ts && self != .avi }

    func holdsAudio(_ codec: String) -> Bool {
        switch self {
        case .mp4: ["aac", "mp3", "ac3", "eac3", "alac"].contains(codec)
        case .mov: ["aac", "mp3", "ac3", "eac3", "alac"].contains(codec) || codec.hasPrefix("pcm_s")
        case .mkv: true
        case .webm: ["opus", "vorbis"].contains(codec)
        case .avi: ["mp3", "ac3"].contains(codec)
        case .ts: ["aac", "mp3", "mp2", "ac3", "eac3"].contains(codec)
        case .m4a, .alac, .m4r: ["aac", "alac"].contains(codec)
        case .ogg: ["vorbis", "opus", "flac"].contains(codec)
        case .wav: ["pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le"].contains(codec)
        case .aiff: ["pcm_s16be", "pcm_s24be"].contains(codec)
        default: codec == audioCodec
        }
    }

    /// What sound is encoded to for a file of this kind, by ffmpeg's name.
    var audioCodec: String? {
        switch self {
        case .mp4, .mov, .mkv, .ts, .m4a, .m4r: "aac"
        case .webm, .opus: "opus"
        case .avi, .mp3: "mp3"
        case .ogg: "vorbis"
        case .alac, .flac, .wavpack, .ac3: rawValue
        default: nil
        }
    }
}

public enum VideoCodec: String, Codable, Sendable, CaseIterable {
    case h264, hevc, av1, vp9, proRes
    /// What was in AVI files before H.264, for players that know nothing newer.
    case mpeg4
    /// The picture as it is, only in another container.
    case copy
}
