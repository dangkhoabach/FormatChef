import Foundation

public struct Preset: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    /// English for the built-in ones, which the app translates; the user's own words otherwise.
    public var name: String
    public var settings: ConversionSettings

    public init(id: String = UUID().uuidString, name: String, settings: ConversionSettings) {
        self.id = id
        self.name = name
        self.settings = settings
    }

    public var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }
}

extension Preset {
    /// Named after what they are for, not after their settings.
    public static let builtIn: [Preset] = [
        // Video
        Preset(id: "plays-everywhere", name: "Plays everywhere", settings: ConversionSettings(
            format: .mp4, video: VideoSettings(codec: .h264, keepsMatchingVideo: true))),
        Preset(id: "smaller", name: "Smaller, still looks good", settings: ConversionSettings(
            format: .mp4, video: VideoSettings(codec: .hevc, keepsHDR: true), audio: AudioSettings(bitRate: 160))),
        Preset(id: "smallest", name: "Smallest file", settings: ConversionSettings(
            format: .mp4, video: VideoSettings(codec: .av1, keepsHDR: true), audio: AudioSettings(bitRate: 128))),
        Preset(id: "under-10-mb", name: "Under 10 MB", settings: targetSize(10)),
        Preset(id: "under-25-mb", name: "Under 25 MB", settings: targetSize(25)),
        Preset(id: "under-50-mb", name: "Under 50 MB", settings: targetSize(50)),
        Preset(id: "under-100-mb", name: "Under 100 MB", settings: targetSize(100)),
        Preset(id: "older-devices", name: "Older TVs and devices", settings: ConversionSettings(
            format: .mp4, video: VideoSettings(codec: .h264, maxShortSide: 1080, maxFrameRate: 30), audio: AudioSettings(bitRate: 160, channels: 2, sampleRate: 48_000))),
        Preset(id: "editing", name: "Video editing", settings: ConversionSettings(
            format: .mov, video: VideoSettings(codec: .proRes, keepsHDR: true))),
        Preset(id: "transparent", name: "Keeps transparency", settings: ConversionSettings(
            format: .mov, video: VideoSettings(codec: .proRes, keepsHDR: true, keepsTransparency: true))),
        Preset(id: "web", name: "Web page", settings: ConversionSettings(
            format: .webm, video: VideoSettings(codec: .vp9, maxShortSide: 1080, keepsDetails: false), audio: AudioSettings(bitRate: 128))),
        Preset(id: "transparent-web", name: "Transparent, for the web", settings: ConversionSettings(
            format: .webm, video: VideoSettings(codec: .vp9, maxShortSide: 1080, keepsTransparency: true, keepsDetails: false), audio: AudioSettings(bitRate: 128))),
        Preset(id: "avi", name: "Very old players", settings: ConversionSettings(
            format: .avi, video: VideoSettings(codec: .mpeg4, maxShortSide: 576, maxFrameRate: 30), audio: AudioSettings(bitRate: 160, channels: 2, sampleRate: 48_000))),
        Preset(id: "ts", name: "TS for broadcast and recorders", settings: ConversionSettings(
            format: .ts, video: VideoSettings(codec: .h264, keepsMatchingVideo: true))),
        Preset(id: "container-only", name: "Change the container only", settings: ConversionSettings(
            format: .mp4, video: VideoSettings(codec: .copy))),
        // Animation
        Preset(id: "gif", name: "GIF", settings: ConversionSettings(format: .gif)),
        Preset(id: "animated-webp", name: "Animated WebP", settings: ConversionSettings(
            format: .animatedWebP, animation: AnimationSettings(maxLongSide: 640, frameRate: 15))),
        Preset(id: "apng", name: "APNG", settings: ConversionSettings(format: .apng)),
        // Audio
        Preset(id: "mp3", name: "MP3", settings: ConversionSettings(format: .mp3)),
        Preset(id: "m4a", name: "M4A (AAC)", settings: ConversionSettings(format: .m4a)),
        Preset(id: "opus", name: "Opus", settings: ConversionSettings(format: .opus, audio: AudioSettings(bitRate: 128))),
        Preset(id: "flac", name: "FLAC", settings: ConversionSettings(format: .flac)),
        Preset(id: "alac", name: "M4A (ALAC)", settings: ConversionSettings(format: .alac)),
        Preset(id: "wav", name: "WAV", settings: ConversionSettings(format: .wav)),
        Preset(id: "aiff", name: "AIFF", settings: ConversionSettings(format: .aiff)),
        Preset(id: "ogg", name: "OGG", settings: ConversionSettings(format: .ogg)),
        Preset(id: "wavpack", name: "WavPack", settings: ConversionSettings(format: .wavpack)),
        Preset(id: "ac3", name: "AC3", settings: ConversionSettings(format: .ac3, audio: AudioSettings(bitRate: 224))),
        Preset(id: "ringtone", name: "Ringtone for iPhone", settings: ConversionSettings(format: .m4r)),
        // Subtitles
        Preset(id: "srt", name: "SRT", settings: ConversionSettings(format: .srt)),
        Preset(id: "vtt", name: "VTT", settings: ConversionSettings(format: .vtt)),
        Preset(id: "ass", name: "ASS", settings: ConversionSettings(format: .ass)),
        // Images
        Preset(id: "jpeg", name: "JPEG", settings: ConversionSettings(format: .jpeg)),
        Preset(id: "png", name: "PNG", settings: ConversionSettings(format: .png)),
        Preset(id: "heic", name: "HEIC", settings: ConversionSettings(format: .heic)),
        Preset(id: "webp", name: "WebP", settings: ConversionSettings(format: .webp)),
        Preset(id: "avif", name: "AVIF", settings: ConversionSettings(format: .avif)),
        Preset(id: "jpeg-xl", name: "JPEG XL", settings: ConversionSettings(format: .jxl)),
        Preset(id: "jpeg-xl-lossless", name: "JPEG XL, nothing lost", settings: ConversionSettings(format: .jxl, image: ImageSettings(lossless: true))),
        Preset(id: "tiff", name: "TIFF", settings: ConversionSettings(format: .tiff)),
        Preset(id: "web-image", name: "Image for the web", settings: ConversionSettings(
            format: .webp, image: ImageSettings(resize: .longSide(1920), quality: 80, keepsMetadata: false))),
        Preset(id: "picture-under-200-kb", name: "Under 200 KB", settings: pictureSize(200)),
        Preset(id: "picture-under-500-kb", name: "Under 500 KB", settings: pictureSize(500)),
        Preset(id: "picture-under-1-mb", name: "Under 1 MB", settings: pictureSize(1000)),
        Preset(id: "picture-under-2-mb", name: "Under 2 MB", settings: pictureSize(2000)),
        Preset(id: "pdf", name: "PDF", settings: ConversionSettings(format: .pdf)),
        Preset(id: "ico", name: "Icon for Windows and the web", settings: ConversionSettings(format: .ico)),
        Preset(id: "icns", name: "Icon for a Mac app", settings: ConversionSettings(format: .icns)),
        Preset(id: "jp2", name: "JPEG 2000", settings: ConversionSettings(format: .jp2)),
        Preset(id: "psd", name: "PSD", settings: ConversionSettings(format: .psd)),
        Preset(id: "bmp", name: "BMP", settings: ConversionSettings(format: .bmp)),
        // Pictures out of a film
        Preset(id: "every-frame", name: "Every frame", settings: ConversionSettings(format: .png, frames: FrameSettings(mode: .every))),
        Preset(id: "picture-every-second", name: "A picture every second", settings: ConversionSettings(
            format: .jpeg, image: ImageSettings(quality: 90), frames: FrameSettings(mode: .perSecond(1)))),
        Preset(id: "picture-of-each-scene", name: "A picture of each scene", settings: ConversionSettings(
            format: .jpeg, image: ImageSettings(quality: 90), frames: FrameSettings(mode: .scenes(0.3)))),
    ]

    public static func builtIn(_ id: String) -> Preset? { builtIn.first { $0.id == id } }

    /// Megabytes of a million bytes, as Finder counts them; the services that count 1,048,576 allow a little more.
    private static func targetSize(_ megabytes: Int64) -> ConversionSettings {
        ConversionSettings(format: .mp4, video: VideoSettings(codec: .h264, rate: .targetSize(megabytes * 1_000_000)), audio: AudioSettings(bitRate: 128))
    }

    private static func pictureSize(_ kilobytes: Int64) -> ConversionSettings {
        ConversionSettings(format: .jpeg, image: ImageSettings(quality: 90, maxBytes: kilobytes * 1000))
    }

    /// What a file gets before anything was chosen for its kind.
    public static func initial(for kind: MediaKind) -> Preset {
        let id = switch kind { case .video: "plays-everywhere"; case .audio: "mp3"; case .image: "jpeg"; case .subtitles: "srt" }
        return builtIn(id)!
    }
}
