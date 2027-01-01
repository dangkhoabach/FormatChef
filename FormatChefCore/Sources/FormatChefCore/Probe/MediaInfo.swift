import Foundation

/// What a file is, for deciding which presets fit it.
public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case video, audio, image
    /// A file with nothing but subtitles in it.
    case subtitles
}

/// A width and height in pixels.
public struct PixelSize: Hashable, Codable, Sendable {
    public var width: Int
    public var height: Int

    public init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }

    /// The side a name like "1080p" counts, so a portrait video of 1080 × 1920 is 1080p too.
    public var shortSide: Int { min(width, height) }
    public var longSide: Int { max(width, height) }
    public var pixels: Int { width * height }
}

public struct VideoStream: Hashable, Codable, Sendable {
    /// ffmpeg's number of the stream in the file.
    public var index: Int
    public var codec: String
    /// As it is shown: turned upright, with square pixels.
    public var size: PixelSize
    public var frameRate: Double
    public var bitDepth: Int
    public var pixelFormat: String
    /// "smpte2084" (PQ) and "arib-std-b67" (HLG) are HDR.
    public var colorTransfer: String?
    /// The matrix the colours are coded with, "unknown" when the file doesn't say; nothing where nobody asked, as in lists saved by older versions.
    public var colorSpace: String?
    /// "tv" or "pc" for the narrow or the whole range of values; nil when the file doesn't say.
    public var colorRange: String?
    public var isInterlaced: Bool
    public var hasSquarePixels: Bool
    /// The turn stored in the file, which players apply; 0, 90, 180 or 270.
    public var rotation: Int
    public var bitRate: Int?

    public init(
        index: Int = 0, codec: String, size: PixelSize, frameRate: Double = 30, bitDepth: Int = 8, pixelFormat: String = "yuv420p",
        colorTransfer: String? = nil, colorSpace: String? = nil, colorRange: String? = nil, isInterlaced: Bool = false, hasSquarePixels: Bool = true, rotation: Int = 0, bitRate: Int? = nil
    ) {
        self.index = index
        self.codec = codec
        self.size = size
        self.frameRate = frameRate
        self.bitDepth = bitDepth
        self.pixelFormat = pixelFormat
        self.colorTransfer = colorTransfer
        self.colorSpace = colorSpace
        self.colorRange = colorRange
        self.isInterlaced = isInterlaced
        self.hasSquarePixels = hasSquarePixels
        self.rotation = rotation
        self.bitRate = bitRate
    }

    public var isHDR: Bool { colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67" }

    /// Whether parts of it can be see-through.
    public var hasAlpha: Bool { pixelFormat.hasPrefix("yuva") || pixelFormat.hasPrefix("gbrap") || ["rgba", "bgra", "argb", "abgr"].contains { pixelFormat.hasPrefix($0) } }

    /// HD that doesn't say its matrix is BT.709, as players take it. ffmpeg takes everything unlabelled as BT.601, which only fits smaller films.
    var isUnlabelledHD: Bool {
        colorSpace == "unknown" && !isHDR && pixelFormat.hasPrefix("yuv") && (size.longSide >= 1280 || size.shortSide > 576)
    }
}

public struct AudioStream: Hashable, Codable, Sendable, Identifiable {
    public var index: Int
    public var codec: String
    public var channels: Int
    public var sampleRate: Int
    public var bitDepth: Int
    public var bitRate: Int?
    public var language: String?
    public var title: String?
    /// Where the speakers stand, in ffmpeg's words: "5.1(side)", "7.1"; nil when the file doesn't say, or nobody asked.
    public var layout: String?

    public init(
        index: Int = 1, codec: String, channels: Int = 2, sampleRate: Int = 48_000, bitDepth: Int = 16,
        bitRate: Int? = nil, language: String? = nil, title: String? = nil, layout: String? = nil
    ) {
        self.index = index
        self.codec = codec
        self.channels = channels
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitRate = bitRate
        self.language = language
        self.title = title
        self.layout = layout
    }

    public var id: Int { index }
}

public struct SubtitleStream: Hashable, Codable, Sendable {
    public var index: Int
    public var codec: String
    public var language: String?
    public var title: String?

    public init(index: Int = 2, codec: String, language: String? = nil, title: String? = nil) {
        self.index = index
        self.codec = codec
        self.language = language
        self.title = title
    }

    /// Text can be written in another container's own form; pictures of text can't.
    public var isText: Bool { ["subrip", "ass", "ssa", "webvtt", "mov_text", "ttml", "text"].contains(codec) }
}

/// When, where and with what a film was recorded, as the file says it.
public struct Recording: Hashable, Codable, Sendable {
    /// "2026-06-01T10:04:05+0700"; nil when it is only the day of the file.
    public var date: String?
    /// "+21.0300+105.8500+010.000/"
    public var place: String?
    public var make: String?
    public var model: String?

    public init(date: String? = nil, place: String? = nil, make: String? = nil, model: String? = nil) {
        self.date = date
        self.place = place
        self.make = make
        self.model = model
    }
}

/// What FormatChef knows about a file before converting it.
public struct MediaInfo: Hashable, Codable, Sendable {
    public var kind: MediaKind
    /// Short name of the container or picture format, as shown: "MKV", "HEIC".
    public var formatName: String
    public var fileSize: Int64
    /// Seconds; nil for pictures and for files that don't say.
    public var duration: Double?
    /// Where the file's own clock starts, which is not always 0.
    public var startTime: Double
    public var video: VideoStream?
    /// The stream that holds a song's cover.
    public var coverIndex: Int?
    public var coverSize: PixelSize?
    public var audio: [AudioStream]
    public var subtitles: [SubtitleStream]
    /// Of a picture.
    public var imageSize: PixelSize?
    /// A JPEG XL that a JPEG was packed into: that very file can be had back.
    public var holdsJPEG: Bool?
    /// A picture of lines and areas (SVG), which can be drawn at any size; `imageSize` is the one it is drawn at when none is asked for.
    public var isDrawing: Bool?
    /// A picture macOS can't read and ffmpeg can.
    public var needsDecoding: Bool?
    /// Of a film that is still to be made from pictures.
    public var pictureCount: Int?
    /// Of a TIFF with more than one.
    public var pageCount: Int?
    /// Of a photo that gets brighter than white on a screen that can.
    public var gainMap: GainMap?
    /// Of a film that says something about it.
    public var recording: Recording?

    /// ffmpeg can't jump to a moment of a moving WebP: asked to start anywhere, even at its beginning, it reads nothing.
    var canBeSearched: Bool { formatName != "WEBP_ANIM" }

    public init(
        kind: MediaKind, formatName: String = "", fileSize: Int64 = 0, duration: Double? = nil, startTime: Double = 0,
        video: VideoStream? = nil, coverIndex: Int? = nil, audio: [AudioStream] = [], subtitles: [SubtitleStream] = [],
        imageSize: PixelSize? = nil, holdsJPEG: Bool? = nil
    ) {
        self.kind = kind
        self.formatName = formatName
        self.fileSize = fileSize
        self.duration = duration
        self.startTime = startTime
        self.video = video
        self.coverIndex = coverIndex
        self.audio = audio
        self.subtitles = subtitles
        self.imageSize = imageSize
        self.holdsJPEG = holdsJPEG
    }

    /// How much brighter each part of a photo gets is a picture of its own in the file.
    public enum GainMap: String, Codable, Sendable {
        /// In grey, which FormatChef takes over.
        case gray
        /// In colour, which ImageIO doesn't hand out.
        case color
    }
}

extension MediaInfo {
    /// Whether the JPEG this JPEG XL was made from can be had back: only when nothing about it is to change.
    public func canGiveJPEGBack(_ settings: ConversionSettings, crop: CropArea?) -> Bool {
        holdsJPEG == true && settings.format == .jpeg && settings.image.resize == .original && crop == nil && settings.image.keepsMetadata
    }

    /// What many pictures are as a film, before it is made.
    public static func sequence(_ options: SequenceOptions) -> MediaInfo {
        let pictures = options.pictures, settings = options.settings
        var info = MediaInfo(
            kind: .video, fileSize: settings.usesRaw ? pictures.rawBytes : pictures.bytes, duration: settings.duration(pictures.count),
            video: VideoStream(codec: "rawvideo", size: options.frameSize, frameRate: settings.picturesPerSecond(pictures.count), pixelFormat: "bgra")
        )
        info.pictureCount = pictures.count
        return info
    }

    /// What sound is together with the one picture shown while it plays.
    static func still(_ picture: StillPicture, _ sound: MediaInfo) -> MediaInfo {
        var info = sound
        info.kind = .video
        info.video = VideoStream(index: -1, codec: "still", size: picture.size, frameRate: CommandPlanner.stillFrameRate)
        return info
    }

    /// What several files are as one: as long as all of them, with the picture and the sound of the first.
    static func joined(_ parts: [JoinedPart]) -> MediaInfo {
        var info = parts[0].info
        info.fileSize = parts.reduce(0) { $0 + $1.fileShare }
        info.duration = parts.reduce(0) { $0 + $1.duration }
        info.startTime = 0
        info.coverIndex = nil
        info.subtitles = []
        if let video = info.video, let crop = parts[0].crop { info.video?.size = crop.size(in: video.size) }
        info.video?.rotation = 0
        info.video?.isInterlaced = false
        info.video?.hasSquarePixels = true
        info.video?.frameRate = parts.compactMap(\.info.video?.frameRate).max() ?? 30
        // HDR beside ordinary colour becomes ordinary colour.
        if Set(parts.map { $0.info.video?.colorTransfer }).count > 1 {
            info.video?.colorTransfer = nil
            info.video?.bitDepth = 8
        }
        let tracks = parts.compactMap(\.info.audio.first)
        info.audio = tracks.first.map { first in
            var track = first
            // More than stereo only where all of them have it.
            track.channels = Set(tracks.map(\.channels)) == [first.channels] && [1, 6, 8].contains(first.channels) ? first.channels : 2
            track.language = nil
            track.title = nil
            // Each of them is brought to the usual one of that many.
            track.layout = nil
            return [track]
        } ?? []
        return info
    }
}

private extension JoinedPart {
    /// Of the file's bytes, as many as belong to what is taken from it.
    var fileShare: Int64 {
        guard cut != nil, let whole = info.duration, whole > 0 else { return info.fileSize }
        return Int64(Double(info.fileSize) * min(1, duration / whole))
    }
}
