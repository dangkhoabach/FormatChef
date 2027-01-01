import Foundation

/// How good the picture should be. Each step is a setting of its own for each encoder (`EncoderTable`).
public enum VideoQuality: String, Codable, Sendable, CaseIterable {
    case low, standard, high, best
}

/// What decides how many bits the picture gets.
public enum VideoRate: Hashable, Codable, Sendable {
    case quality(VideoQuality)
    /// Kilobits a second.
    case bitRate(Int)
    /// The whole file, picture and sound, at most this many bytes.
    case targetSize(Int64)
}

public struct VideoSettings: Hashable, Codable, Sendable {
    public var codec: VideoCodec
    public var rate: VideoRate
    /// The most the short side may have, as in "1080p"; nil keeps the size. Never enlarges.
    public var maxShortSide: Int?
    /// Frames a second at most; nil keeps them.
    public var maxFrameRate: Double?
    /// Clockwise: 0, 90, 180 or 270.
    public var rotation: Int
    /// Leaves the picture as it is when the file already has what is asked for: nothing is lost and it takes no time.
    public var keepsMatchingVideo: Bool
    /// HDR stays HDR where the codec allows it; otherwise it becomes ordinary colour.
    public var keepsHDR: Bool
    /// ProRes and VP9 only: what is see-through stays so. Larger, and encoded by the processor.
    public var keepsTransparency: Bool?
    /// Day, place, camera and title; nil keeps them, as for pictures.
    public var keepsDetails: Bool?

    public init(
        codec: VideoCodec, rate: VideoRate = .quality(.standard), maxShortSide: Int? = nil, maxFrameRate: Double? = nil,
        rotation: Int = 0, keepsMatchingVideo: Bool = false, keepsHDR: Bool = false, keepsTransparency: Bool? = nil, keepsDetails: Bool? = nil
    ) {
        self.codec = codec
        self.rate = rate
        self.maxShortSide = maxShortSide
        self.maxFrameRate = maxFrameRate
        self.rotation = rotation
        self.keepsMatchingVideo = keepsMatchingVideo
        self.keepsHDR = keepsHDR
        self.keepsTransparency = keepsTransparency
        self.keepsDetails = keepsDetails
    }
}

public struct AudioSettings: Hashable, Codable, Sendable {
    /// Kilobits a second for stereo; nil for formats that lose nothing.
    public var bitRate: Int?
    /// 1 or 2 mixes down; nil keeps the channels.
    public var channels: Int?
    /// In hertz; nil keeps it.
    public var sampleRate: Int?
    /// How loud the whole of it should be, in LUFS; nil keeps it.
    public var loudness: Double?
    /// For files of sound: true takes the track as it is wherever the new file can hold it, false always encodes it.
    /// Nil takes it as it is when it is already what is asked for: encoding it again only makes it worse.
    public var keepsSound: Bool?

    public init(bitRate: Int? = 192, channels: Int? = nil, sampleRate: Int? = nil, loudness: Double? = nil, keepsSound: Bool? = nil) {
        self.bitRate = bitRate
        self.channels = channels
        self.sampleRate = sampleRate
        self.loudness = loudness
        self.keepsSound = keepsSound
    }
}

public struct AnimationSettings: Hashable, Codable, Sendable {
    /// The longest side in pixels; never enlarges.
    public var maxLongSide: Int
    public var frameRate: Double

    public init(maxLongSide: Int = 480, frameRate: Double = 12) {
        self.maxLongSide = maxLongSide
        self.frameRate = frameRate
    }
}

public enum ImageResize: Hashable, Codable, Sendable {
    case original
    /// The longest side in pixels; never enlarges.
    case longSide(Int)
    case percent(Int)
}

public struct ImageSettings: Hashable, Codable, Sendable {
    public var resize: ImageResize
    /// 1 to 100; PNG and TIFF lose nothing and ignore it.
    public var quality: Int
    /// Camera, date and place. The colour profile always stays.
    public var keepsMetadata: Bool
    /// JPEG XL only: every pixel stays, and a JPEG is packed so that the very same file can be had back.
    /// For a JPEG made from such a JPEG XL, false encodes it anew instead of giving that file back.
    public var lossless: Bool?
    /// The file at most this many bytes, in place of a quality; the picture gets smaller when it has to.
    public var maxBytes: Int64?

    public init(resize: ImageResize = .original, quality: Int = 80, keepsMetadata: Bool = true, lossless: Bool? = nil, maxBytes: Int64? = nil) {
        self.resize = resize
        self.quality = quality
        self.keepsMetadata = keepsMetadata
        self.lossless = lossless
        self.maxBytes = maxBytes
    }
}

/// Everything a preset fixes. Only the part that the format's family uses matters.
public struct ConversionSettings: Hashable, Codable, Sendable {
    public var format: OutputFormat
    public var video: VideoSettings
    public var audio: AudioSettings
    public var animation: AnimationSettings
    public var image: ImageSettings
    /// Times the speed of the original; nil keeps it. The sound keeps its pitch.
    public var speed: Double?
    /// More arguments for ffmpeg, as they were typed; `ExtraArguments` reads them.
    public var ffmpegArguments: String?
    /// Takes pictures out of a film, each a file of its own; for the formats of pictures only.
    public var frames: FrameSettings?

    public init(
        format: OutputFormat, video: VideoSettings = VideoSettings(codec: .h264), audio: AudioSettings = AudioSettings(),
        animation: AnimationSettings = AnimationSettings(), image: ImageSettings = ImageSettings(), speed: Double? = nil, ffmpegArguments: String? = nil, frames: FrameSettings? = nil
    ) {
        self.format = format
        self.video = video
        self.audio = audio
        self.animation = animation
        self.image = image
        self.speed = speed
        self.ffmpegArguments = ffmpegArguments
        self.frames = frames
        fit()
    }

    /// Changing the container may leave a codec it can't hold: takes the container's first one then.
    public mutating func setFormat(_ format: OutputFormat) {
        self.format = format
        fit()
    }

    public static let shortSideOf4K = 2160

    /// Pictures out of a film, rather than a picture out of a picture.
    public var takesFrames: Bool { format.family == .image && frames != nil }

    /// Whether a file of that kind can become what is asked for.
    public func accepts(_ info: MediaInfo) -> Bool {
        if takesFrames { return FramesPlanner.formats.contains(format) && info.video != nil && info.pictureCount == nil }
        return info.pictureCount == nil ? format.accepts(info) : makesFilms
    }

    /// Whether many pictures can become one film with this. They have to be encoded, and once: there is no film yet to leave as it is or to try sizes on.
    public var makesFilms: Bool {
        if case .targetSize = video.rate, format.family == .video { return false }
        return format.family == .animation || format.family == .video && video.codec != .copy
    }

    private mutating func fit() {
        if format.family == .video, !format.videoCodecs.contains(video.codec) { video.codec = format.videoCodecs[0] }
    }
}

// MARK: - What is chosen for one file

public struct TimeRangeCut: Hashable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// Nothing is encoded again; starts at the key frame before the chosen point.
        case fast
        /// To the frame; the picture is encoded again.
        case exact
    }

    /// Seconds from the start of the file.
    public var start: Double
    public var end: Double
    public var mode: Mode

    public init(start: Double, end: Double, mode: Mode = .exact) {
        self.start = start
        self.end = end
        self.mode = mode
    }

    public var duration: Double { max(0, end - start) }
}

public enum AudioChoice: Hashable, Codable, Sendable {
    /// Every track where the container holds several, the first one where it holds one.
    case all
    /// ffmpeg's number of the stream.
    case track(Int)
    case none
    /// The sound of another file in place of the video's own.
    case replace(URL)
}

public struct SubtitleStyle: Hashable, Codable, Sendable {
    public enum Position: String, Codable, Sendable, CaseIterable {
        case bottom, top
    }

    public var fontName: String
    /// On a picture 288 lines high, as libass counts; it grows with the picture.
    public var fontSize: Int
    public var position: Position

    public init(fontName: String = "Helvetica Neue", fontSize: Int = 18, position: Position = .bottom) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.position = position
    }
}

public struct SubtitleChoice: Hashable, Codable, Sendable {
    public enum Mode: Hashable, Codable, Sendable {
        /// A track the player can switch on and off.
        case track
        /// Drawn onto the picture.
        case burned(SubtitleStyle)
    }

    public var file: URL
    public var mode: Mode
    /// Three letters, as containers write it: "vie", "eng".
    public var language: String?

    public init(file: URL, mode: Mode = .track, language: String? = nil) {
        self.file = file
        self.mode = mode
        self.language = language
    }
}

/// The part of the picture that stays, as shares of its width and height from the top left corner, before it is turned.
public struct CropArea: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// In pixels of a picture of that size.
    public func size(in size: PixelSize) -> PixelSize {
        PixelSize(max(1, Int((Double(size.width) * width).rounded())), max(1, Int((Double(size.height) * height).rounded())))
    }
}

/// The cover of a song, when it isn't to stay what it is.
public enum CoverChoice: Hashable, Codable, Sendable {
    case none
    case replace(URL)
}

/// The one picture that is shown while the sound of the file plays, which makes a film of it.
public struct StillPicture: Hashable, Codable, Sendable {
    /// Nil for the cover the song has already.
    public var file: URL?
    public var size: PixelSize

    public init(file: URL?, size: PixelSize) {
        self.file = file
        self.size = size
    }
}

/// One of several files made into one.
public struct JoinedPart: Hashable, Codable, Sendable {
    public var source: URL
    public var info: MediaInfo
    public var cut: TimeRangeCut?
    public var crop: CropArea?

    public init(source: URL, info: MediaInfo, cut: TimeRangeCut? = nil, crop: CropArea? = nil) {
        self.source = source
        self.info = info
        self.cut = cut
        self.crop = crop
    }

    public var duration: Double { cut?.duration ?? info.duration ?? 0 }
}

public struct FileOptions: Hashable, Codable, Sendable {
    public var cut: TimeRangeCut?
    /// Several parts of the file, put together in the new one; `cut` is nil then.
    public var parts: [TimeRangeCut]?
    /// Which of the files it was divided into this one is, from 1.
    public var partNumber: Int?
    public var crop: CropArea?
    public var audio: AudioChoice
    public var subtitles: SubtitleChoice?
    /// The files this one is put together from, in order, itself included; empty for a file by itself.
    public var joined: [JoinedPart]
    /// The pictures this film is made from.
    public var sequence: SequenceOptions?
    public var cover: CoverChoice?
    public var still: StillPicture?
    /// Which subtitles go into a file of their own, by ffmpeg's number of the stream; nil for the first.
    public var subtitleTrack: Int?

    public init(
        cut: TimeRangeCut? = nil, parts: [TimeRangeCut]? = nil, crop: CropArea? = nil, audio: AudioChoice = .all, subtitles: SubtitleChoice? = nil, joined: [JoinedPart] = [],
        cover: CoverChoice? = nil, still: StillPicture? = nil, subtitleTrack: Int? = nil
    ) {
        self.cut = cut
        self.parts = parts
        self.crop = crop
        self.audio = audio
        self.subtitles = subtitles
        self.joined = joined
        self.cover = cover
        self.still = still
        self.subtitleTrack = subtitleTrack
    }

    /// Seconds of the original that go into the new file; nil when all of it does.
    public var keptDuration: Double? { parts.map { $0.reduce(0) { $0 + $1.duration } } ?? cut?.duration }

    /// Several parts of one file are put together the way several files are: what the file is then, and how it is made.
    func assembled(_ source: URL, _ info: MediaInfo) -> (options: FileOptions, info: MediaInfo) {
        if let sequence {
            // Pictures go in whole, and all of them.
            var options = self
            (options.cut, options.parts, options.crop, options.joined) = (nil, nil, nil, [])
            return (options, .sequence(sequence))
        }
        guard let parts, joined.isEmpty else { return (self, info) }
        var file = info, options = self
        // One sound goes in: the one chosen, or the first.
        if case .track(let index) = audio {
            file.audio = info.audio.filter { $0.index == index }
            options.audio = .all
        }
        options.joined = parts.map { JoinedPart(source: source, info: file, cut: $0, crop: crop) }
        options.crop = nil
        // A subtitle track can't be taken apart; one drawn on the picture is drawn on each part.
        if case .track = subtitles?.mode { options.subtitles = nil }
        return (options, .joined(options.joined))
    }
}
