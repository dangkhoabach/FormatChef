import Foundation

/// One run of ffmpeg, without the path of the file it writes, which goes last.
public struct CommandPlan: Hashable, Sendable {
    public var arguments: [String]
    /// The picture is encoded again: the slow kind of work, one at a time.
    public var encodesVideo: Bool
    /// The picture goes in as it is.
    public var copiesVideo: Bool
    /// Seconds the new file will last; nil when the original doesn't say.
    public var duration: Double?
    /// Of the picture written.
    public var outputSize: PixelSize?
    /// Pictures a second in the new file, when the picture is encoded.
    public var frameRate: Double?
    /// A subtitle file ffmpeg reads by the name `CommandPlanner.subtitleName(for:)` in the folder it runs in: a copy in UTF-8,
    /// and a path of the user's would have to be escaped three times over inside a filter.
    public var subtitleFile: URL?
    /// A picture ffmpeg reads by the name `CommandPlanner.pictureName` in the folder it runs in: any kind may be chosen, and this is one it reads.
    public var picture: URL?
    /// What ffmpeg waits for on its standard input, when the film is made of pictures.
    public var frames: FrameShape?
    /// How many frames the film has to have then; one more or less where the pictures stand still for a while.
    public var frameCount: Int?
}

/// Turns what a file is and what is wanted into ffmpeg's arguments. Pure: the same input always gives the same command.
/// The arguments are an array handed to the program; no shell reads them.
public enum CommandPlanner {
    /// What the search for a size sets in place of the settings' own rate and size.
    public struct Attempt: Hashable, Sendable {
        /// Bits a second for the picture.
        public var videoBitRate: Int
        public var audioKilobits: Int
        /// The short side; nil keeps the size.
        public var shortSide: Int?

        public init(videoBitRate: Int, audioKilobits: Int, shortSide: Int?) {
            self.videoBitRate = videoBitRate
            self.audioKilobits = audioKilobits
            self.shortSide = shortSide
        }
    }

    public static func plan(
        source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions = FileOptions(),
        chip: EncoderChip = .current, attempt: Attempt? = nil, loudness: [SoundSource: Loudness] = [:]
    ) throws -> CommandPlan {
        var command = Command(source: source, info: info, settings: settings, options: options, chip: chip, attempt: attempt, loudness: loudness)
        return try command.build()
    }

    /// A few seconds of the picture alone, encoded the same way, to see how large the whole would be.
    public static func samplePlan(
        source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions = FileOptions(),
        at start: Double, duration: Double, chip: EncoderChip = .current, attempt: Attempt? = nil
    ) throws -> CommandPlan {
        var source = source, options = options, start = start
        var info = info, settings = settings
        // Of several files, the one that is on at that moment, at the size all of them get.
        if let last = options.joined.last {
            var part = last, passed = 0.0
            for next in options.joined {
                part = next
                if start < passed + next.duration { break }
                passed += next.duration
            }
            settings.video.maxShortSide = [settings.video.maxShortSide, info.video?.size.shortSide].compactMap { $0 }.min()
            (source, info, start) = (part.source, part.info, (part.cut?.start ?? 0) + min(start - passed, max(0, part.duration - duration)))
            options.joined = []
            options.crop = part.crop
        }
        options.audio = .none
        options.cut = TimeRangeCut(start: start, end: start + duration, mode: .exact)
        if case .track = options.subtitles?.mode { options.subtitles = nil }
        // What would be kept as it is needs no sample; what is sampled must be encoded.
        settings.video.keepsMatchingVideo = false
        info.subtitles = []
        return try plan(source: source, info: info, settings: settings, options: options, chip: chip, attempt: attempt)
    }

    public static func subtitleName(for file: URL) -> String { "subtitles." + file.pathExtension.lowercased() }
    /// PNG where it is a film's only picture, and JPEG for covers, which every player shows.
    static func pictureName(_ format: OutputFormat) -> String { format.family == .video ? "picture.png" : "picture.jpg" }

    /// Of a film that shows one picture: as many as every player and web page expects, and they cost next to nothing.
    static let stillFrameRate = 25.0
    /// iPhones take no longer ringtone.
    static let longestRingtone = 40.0

    // MARK: - Speed and sound

    /// Times the speed of the original. What is copied as it is, and a picture that doesn't move, keeps its own.
    public static func speed(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Double {
        // A film made of pictures has a speed of its own.
        guard info.pictureCount == nil, [.video, .audio, .animation].contains(settings.format.family), !keepsVideo(info, settings: settings, options: options) else { return 1 }
        return settings.speed ?? 1
    }

    /// Seconds the new file will last.
    public static func duration(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Double? {
        if let count = info.pictureCount, let video = info.video { return Double(count) / pictureRate(video.frameRate, settings: settings) }
        let whole = (options.keptDuration ?? info.duration).map { $0 / speed(info, settings: settings, options: options) }
        return settings.format == .m4r ? whole.map { min($0, longestRingtone) } : whole
    }

    /// Pictures a second in a film made of them. Where that many can't be, the film gets longer: none is ever left out.
    static func pictureRate(_ rate: Double, settings: ConversionSettings) -> Double {
        // A GIF counts hundredths of a second, and browsers slow down what is shown for a single one.
        let most = settings.format == .gif ? 50 : settings.format.family == .video ? settings.video.maxFrameRate ?? .infinity : .infinity
        return min(rate, most)
    }

    /// What has to be listened to first, to bring it to the loudness asked for.
    static func soundsToMeasure(source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> [SoundSource] {
        guard settings.audio.loudness != nil, [.video, .audio].contains(settings.format.family) else { return [] }
        let isVideo = settings.format.family == .video
        if case .replace(let file) = options.audio, isVideo { return [replacing(file)] }
        if options.audio == .none, isVideo { return [] }
        if !options.joined.isEmpty { return options.joined.compactMap { part in part.info.audio.first.map { joined($0, of: part) } } }
        let tracks: [AudioStream] = switch options.audio {
        case .track(let index): info.audio.filter { $0.index == index }
        default: isVideo ? info.audio : Array(info.audio.prefix(1))
        }
        return tracks.map { sound($0, of: source, settings: settings, cut: options.cut) }
    }

    static func sound(_ track: AudioStream, of source: URL, settings: ConversionSettings, cut: TimeRangeCut?, attempt: Attempt? = nil) -> SoundSource {
        let most = mostChannels(settings, attempt: attempt)
        return SoundSource(file: source, stream: track.index, cut: cut, channels: track.channels > most ? most : nil)
    }

    static func replacing(_ file: URL) -> SoundSource { SoundSource(file: file, stream: nil, cut: nil, channels: nil) }
    static func joined(_ track: AudioStream, of part: JoinedPart) -> SoundSource { SoundSource(file: part.source, stream: track.index, cut: part.cut, channels: nil) }

    /// MP3 has no more than stereo, and a file under a size has no room for more.
    static func mostChannels(_ settings: ConversionSettings, attempt: Attempt?) -> Int {
        let most = switch settings.format { case .mp3, .avi, .m4r: 2; case .ac3: 6; default: Int.max }
        return min(settings.audio.channels ?? .max, attempt != nil ? 2 : most)
    }

    /// The one track that goes into a file of sound.
    static func track(_ info: MediaInfo, options: FileOptions) -> AudioStream? {
        if case .track(let index) = options.audio { return info.audio.first { $0.index == index } }
        return info.audio.first
    }

    /// Whether a file of sound gets the track as it is, and nothing is encoded.
    public static func keepsSound(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Bool {
        let wanted = settings.audio, format = settings.format
        guard format.family == .audio, wanted.keepsSound != false, options.joined.isEmpty, options.parts == nil, let track = track(info, options: options),
              format.holdsAudio(track.codec), settings.speed ?? 1 == 1, wanted.loudness == nil,
              settings.ffmpegArguments == nil || (try? ExtraArguments(settings.ffmpegArguments))?.needsEncoding != true
        else { return false }
        // A part of a FLAC taken as it is would still say that it is as long as the whole. Encoding it loses nothing.
        if options.cut != nil, format == .flac { return false }
        if wanted.keepsSound == true { return true }
        guard options.cut == nil, track.codec == format.audioCodec, track.channels <= mostChannels(settings, attempt: nil), wanted.sampleRate == nil || wanted.sampleRate == track.sampleRate else { return false }
        if format.isLossless { return true }
        // The file's own rate says more than the one asked for, which an encoder only comes near.
        guard let has = track.bitRate, let limit = wanted.bitRate else { return false }
        return has <= limit * 1150 * max(1, track.channels / 2)
    }

    /// Whether the sound could go in as it is, if somebody wants that.
    public static func canKeepSound(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Bool {
        var settings = settings
        settings.audio.keepsSound = true
        return keepsSound(info, settings: settings, options: options)
    }

    /// The subtitles that go into a file of their own.
    public static func subtitles(_ info: MediaInfo, options: FileOptions) -> SubtitleStream? {
        info.subtitles.first { $0.isText && (options.subtitleTrack == nil || $0.index == options.subtitleTrack) }
    }

    static func mixed(to channels: Int) -> String { "aformat=channel_layouts=\(channels == 1 ? "mono" : channels == 6 ? "5.1" : "stereo")" }

    // MARK: - The picture

    /// Goes before everything that turns a film into a still or moving picture.
    static func colors(of video: VideoStream) -> [String] { video.isUnlabelledHD ? ["setparams=colorspace=bt709"] : [] }

    /// The size to write: at most `maxShortSide` on the short side, never larger than the picture, and even, which
    /// the encoders ask for.
    public static func outputSize(of size: PixelSize, maxShortSide: Int?, rotation: Int = 0) -> PixelSize {
        let scale = min(1, Double(maxShortSide ?? size.shortSide) / Double(max(size.shortSide, 1)))
        let even = { (side: Int) in max(2, min(side / 2, Int((Double(side) * scale / 2).rounded())) * 2) }
        let fitted = PixelSize(even(size.width), even(size.height))
        return rotation % 180 == 90 ? PixelSize(fitted.height, fitted.width) : fitted
    }

    /// The largest frame the encoder takes and players still show: level 5.2 for H.264, what the Mac's own encoders were tried with for the others.
    static func fitted(_ size: PixelSize, to codec: VideoCodec) -> PixelSize {
        let longest = codec == .h264 ? 4096 : 8192
        // Counted in blocks of 16 by 16.
        let blocks = codec == .h264 ? 36_864 : 138_240
        func fits(_ size: PixelSize) -> Bool { size.longSide <= longest && ((size.width + 15) / 16) * ((size.height + 15) / 16) <= blocks }
        guard !fits(size) else { return size }
        var short = Int(Double(size.shortSide) * min(1, Double(longest) / Double(size.longSide), (Double(blocks * 256) / Double(size.pixels)).squareRoot()))
        while short > 2, !fits(outputSize(of: size, maxShortSide: short)) { short -= 1 }
        return outputSize(of: size, maxShortSide: short)
    }

    /// The size a film is encoded at, before it is turned. The Mac's H.264 encoder refuses larger frames; those of the others go far beyond any film.
    static func filmSize(of size: PixelSize, maxShortSide: Int?, codec: VideoCodec) -> PixelSize {
        let size = outputSize(of: size, maxShortSide: maxShortSide)
        return codec == .h264 ? fitted(size, to: codec) : size
    }

    static func animationSize(of size: PixelSize, maxLongSide: Int) -> PixelSize {
        let scale = min(1, Double(maxLongSide) / Double(max(size.longSide, 1)))
        return PixelSize(max(1, Int((Double(size.width) * scale).rounded())), max(1, Int((Double(size.height) * scale).rounded())))
    }

    /// Whether the picture can go in as it is: asked for, or already all that the settings want.
    public static func keepsVideo(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Bool {
        guard let video = info.video, info.pictureCount == nil, settings.format.family == .video, options.joined.isEmpty, options.parts == nil else { return false }
        let wanted = settings.video
        if wanted.codec == .copy || options.cut?.mode == .fast { return true }
        if case .burned = options.subtitles?.mode { return false }
        guard wanted.keepsMatchingVideo, case .quality = wanted.rate, options.cut == nil, options.crop == nil, settings.speed ?? 1 == 1, wanted.rotation == 0,
              settings.format.holdsVideo(video.codec), video.codec == ffmpegName(wanted.codec), video.rotation == 0 || settings.format.holdsTurn,
              ["yuv420p", "yuvj420p"].contains(video.pixelFormat), !video.isInterlaced, !video.isHDR, video.hasSquarePixels,
              settings.ffmpegArguments == nil || (try? ExtraArguments(settings.ffmpegArguments))?.needsEncoding != true
        else { return false }
        return video.size.shortSide <= wanted.maxShortSide ?? .max && video.frameRate <= (wanted.maxFrameRate ?? .infinity) + 0.01
    }

    /// What a subtitle track becomes in the new file; nil when it can't go in. Pictures of text weigh too much for a file under a size.
    static func subtitleCodec(from codec: String, isText: Bool, in format: OutputFormat, isUnderSize: Bool) -> String? {
        switch format {
        case .mp4, .mov: isText ? "mov_text" : nil
        case .webm: isText ? "webvtt" : nil
        case .mkv: codec == "mov_text" ? "srt" : isText || !isUnderSize ? "copy" : nil
        default: nil
        }
    }

    static func ffmpegName(_ codec: VideoCodec) -> String {
        switch codec { case .h264: "h264"; case .hevc: "hevc"; case .av1: "av1"; case .vp9: "vp9"; case .proRes: "prores"; case .mpeg4: "mpeg4"; case .copy: "" }
    }

    /// Frames from one key frame to the next. Set for every encoder: left alone, ffmpeg asks VideoToolbox for one every 12 frames,
    /// which made files up to twice as large.
    static func keyFrameInterval(_ frameRate: Double) -> Int { max(24, min(240, Int((frameRate * 8).rounded()))) }

    static func seconds(_ value: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value) }
}

private struct Command {
    let source: URL
    let info: MediaInfo
    let settings: ConversionSettings
    let options: FileOptions
    let chip: EncoderChip
    let attempt: CommandPlanner.Attempt?
    let loudness: [SoundSource: Loudness]
    private let speed: Double
    private let duration: Double?

    private var inputs: [String] = []
    private var inputCount = 0
    private var output: [String] = []
    /// Chains of filters that put several files together, or a moving picture and its colours.
    private var graph: [String] = []
    private var needsGraphics = false
    private var frameRate: Double?
    private var frames: FrameShape?
    private var frameCount: Int?
    private var subtitleFile: URL?
    private var picture: URL?
    private var extra = ExtraArguments()

    init(source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions, chip: EncoderChip, attempt: CommandPlanner.Attempt?, loudness: [SoundSource: Loudness]) {
        self.source = source
        self.info = info
        self.settings = settings
        self.options = options
        self.chip = chip
        self.attempt = attempt
        self.loudness = loudness
        speed = CommandPlanner.speed(info, settings: settings, options: options)
        duration = CommandPlanner.duration(info, settings: settings, options: options)
    }

    private var format: OutputFormat { settings.format }
    private var isJoined: Bool { !options.joined.isEmpty }
    private var isSequence: Bool { info.pictureCount != nil }
    private var keepsTransparency: Bool { settings.video.keepsTransparency == true && [.proRes, .vp9].contains(settings.video.codec) }

    mutating func build() throws -> CommandPlan {
        do { extra = try ExtraArguments(settings.ffmpegArguments) } catch { throw ConversionFailure.arguments(error) }
        if settings.takesFrames, let frames = settings.frames { return try takeFrames(frames) }
        if isJoined {
            for part in options.joined { addInput(part.source, start: part.cut?.start, duration: part.cut?.duration) }
        } else if isSequence {
            guard settings.accepts(info) else { throw format.family == .audio ? ConversionFailure.noAudio : .noVideo }
        } else if info.kind == .subtitles {
            addSubtitleInput(source, cut: options.cut)
        } else {
            addInput(source, start: options.cut?.start, duration: options.cut?.duration)
        }
        var size: PixelSize?
        var copies = false
        switch format.family {
        case .video:
            guard let video = info.video else { throw ConversionFailure.noVideo }
            copies = CommandPlanner.keepsVideo(info, settings: settings, options: options)
            if let still = options.still { size = addStill(still) } else { size = try isSequence ? addPictures(video) : addVideo(video, copies: copies) }
            try addSound(copiesVideo: copies)
            addSubtitles()
            addDetails()
        case .animation:
            guard let video = info.video else { throw ConversionFailure.noVideo }
            size = isSequence ? addMovingPictures(video) : addAnimation(video)
        case .audio:
            try addAudioFile()
        case .subtitles:
            guard let stream = CommandPlanner.subtitles(info, options: options), !isJoined else { throw ConversionFailure.noSubtitles }
            output += ["-map", "0:\(stream.index)", "-c:s", format == .srt ? "srt" : format == .vtt ? "webvtt" : "ass"]
        case .image:
            // Pictures go through ImageIO, not ffmpeg.
            throw ConversionFailure.noVideo
        }
        if format.isMP4Family { output += ["-movflags", "+faststart"] }
        // Chapters keep the times of the original.
        if isJoined || speed != 1 { output += ["-map_chapters", "-1"] }

        var arguments = ["-nostdin", "-hide_banner", "-y"]
        if needsGraphics { arguments += ["-init_hw_device", "videotoolbox=gpu", "-filter_hw_device", "gpu"] }
        arguments += inputs + (graph.isEmpty ? [] : ["-filter_complex", graph.joined(separator: ";")]) + output + extra.options + ["-nostats", "-progress", "pipe:1", "-f", format.muxer]
        return CommandPlan(
            arguments: arguments, encodesVideo: size != nil && !copies, copiesVideo: copies,
            duration: duration, outputSize: size, frameRate: frameRate, subtitleFile: subtitleFile, picture: picture, frames: frames, frameCount: frameCount
        )
    }

    /// Pictures out of a film. In place of a file, the pattern of their names goes last; ffmpeg runs in the folder they go into, since a `%` in
    /// a path would be taken for a number.
    private mutating func takeFrames(_ frames: FrameSettings) throws -> CommandPlan {
        guard let video = info.video, settings.accepts(info), !isJoined else { throw ConversionFailure.noVideo }
        let parts = FramesPlanner.parts(options), isKeys = frames.mode == .keyFrames
        var seconds = parts.map { $0.reduce(0) { $0 + $1.upperBound - $1.lowerBound } } ?? info.duration
        // Not every decoder leaves the others out by itself.
        if isKeys { inputs += ["-skip_frame", "nokey"] }
        if case .moment(let second) = frames.mode {
            // At the very end the last frame is still there.
            let last = info.duration.map { max(0, $0 - 1 / video.frameRate) } ?? .infinity
            addInput(source, start: second <= info.duration ?? .infinity ? min(second, last) : second, duration: nil)
            output += ["-frames:v", "1"]
            seconds = nil
        } else {
            addInput(source, start: parts?.first?.lowerBound, duration: parts.map { $0[$0.count - 1].upperBound - $0[0].lowerBound })
        }

        var filters = CommandPlanner.colors(of: video)
        if isKeys { filters.append("select='key'") }
        // The key frames lie seconds apart: nothing of one belongs into the next.
        if video.isInterlaced { filters.append(isKeys ? "estdif=mode=frame" : "bwdif=mode=send_frame") }
        filters += FramesPlanner.selection(frames.mode, parts: parts)
        if let crop = options.crop { filters.append(Self.crop(crop)) }
        if video.isHDR { filters += toSDRFilters() }
        let whole = options.crop?.size(in: video.size) ?? video.size, size = ImageConverter.outputSize(of: whole, resize: settings.image.resize)
        if options.crop != nil || size != video.size || !video.hasSquarePixels { filters += ["scale=\(size.width):\(size.height):flags=lanczos", "setsar=1"] }
        filters += turn + extra.videoFilters
        let turned = settings.video.rotation % 180 == 0 ? size : PixelSize(size.height, size.width)
        filters += ColorRules.picture(format, of: video, size: turned, isDeep: frames.keepsDepth == true && video.bitDepth > 8, isTouched: !extra.videoFilters.isEmpty)

        let encoder = switch format {
        case .jpeg: ["-c:v", "mjpeg", "-q:v", String(EncoderTable.jpeg(settings.image.quality))]
        // A stronger setting takes twice as long and saves nothing worth it.
        case .webp: ["-c:v", "libwebp", "-quality", String(settings.image.quality), "-compression_level", "2"]
        case .tiff: ["-c:v", "tiff", "-compression_algo", "deflate"]
        default: ["-c:v", "png", "-compression_level", "1"]
        }
        output += ["-map", "0:\(video.index)", "-vf", filters.joined(separator: ","), "-fps_mode", "passthrough"] + encoder
        let graphics = needsGraphics ? ["-init_hw_device", "videotoolbox=gpu", "-filter_hw_device", "gpu"] : []
        return CommandPlan(
            arguments: ["-nostdin", "-hide_banner", "-y"] + graphics + inputs + output + extra.options + ["-nostats", "-progress", "pipe:1", "-f", "image2"],
            encodesVideo: true, copiesVideo: false, duration: seconds, outputSize: turned
        )
    }

    private mutating func addInput(_ file: URL, named name: String? = nil, start: Double?, duration: Double?) {
        // What can't be searched is read from its start, and what lies before and behind is left out on the way into the new file.
        if file == source, !info.canBeSearched {
            if let start, start > 0 { output += ["-ss", CommandPlanner.seconds(start)] }
            if let duration { output += ["-t", CommandPlanner.seconds(duration)] }
        } else {
            if let start { inputs += ["-ss", CommandPlanner.seconds(start)] }
            if let duration { inputs += ["-t", CommandPlanner.seconds(duration)] }
        }
        // ffmpeg's own decoders leave out what is see-through.
        if file == source, let video = info.video, video.hasAlpha, ["vp9", "vp8"].contains(video.codec) { inputs += ["-c:v", video.codec == "vp9" ? "libvpx-vp9" : "libvpx"] }
        // Files only, and time stamps for the containers (AVI) that leave them out.
        inputs += ["-protocol_whitelist", "file,pipe,fd", "-fflags", "+genpts", "-i", name ?? file.path]
        inputCount += 1
    }

    // MARK: Several files as one

    /// Puts the files after each other: each picture fitted into the first one's size on black, each sound at its loudness,
    /// silence where a file has none.
    private mutating func join(size: PixelSize?, frameRate: Double, toSDR: Bool, withSound: Bool) {
        var pads = ""
        let track = info.audio.first
        let layout = switch track?.channels { case 1: "mono"; case 6: "5.1"; case 8: "7.1"; default: "stereo" }
        let sampleRate = track?.sampleRate ?? 48_000
        for (number, part) in options.joined.enumerated() {
            if let size, let video = part.info.video {
                var filters = format.family == .animation ? CommandPlanner.colors(of: video) : []
                if video.isInterlaced { filters.append("bwdif=mode=send_frame") }
                filters.append("fps=\(Self.rate(frameRate))")
                if let crop = part.crop { filters.append(Self.crop(crop)) }
                let shape = part.crop?.size(in: video.size) ?? video.size
                // Square pixels first: the fitting counts them.
                if !video.hasSquarePixels { filters.append("scale=\(shape.width):\(shape.height)") }
                filters += [
                    "scale=\(size.width):\(size.height):force_original_aspect_ratio=decrease:force_divisible_by=2:flags=lanczos",
                    "pad=\(size.width):\(size.height):(ow-iw)/2:(oh-ih)/2", "setsar=1",
                ]
                if video.isHDR, toSDR { filters += toSDRFilters() }
                // Parts of one film: its subtitles count from the start of that film.
                if options.parts != nil, let subtitles = options.subtitles, case .burned(let style) = subtitles.mode {
                    filters += turn + burn(subtitles.file, style: style, from: part.cut?.start)
                }
                filters.append("format=\(toSDR || !video.isHDR ? "yuv420p" : "p010le")")
                graph.append("[\(number):\(video.index)]\(filters.joined(separator: ","))[v\(number)]")
                pads += "[v\(number)]"
            }
            guard withSound else { continue }
            let form = "aformat=sample_rates=\(sampleRate):channel_layouts=\(layout)"
            if let sound = part.info.audio.first {
                let filters = [level(CommandPlanner.joined(sound, of: part)), form].compactMap { $0 }
                graph.append("[\(number):\(sound.index)]\(filters.joined(separator: ","))[a\(number)]")
            } else {
                graph.append("anullsrc=sample_rate=\(sampleRate):channel_layout=\(layout),atrim=duration=\(CommandPlanner.seconds(part.duration)),\(form)[a\(number)]")
            }
            pads += "[a\(number)]"
        }
        graph.append("\(pads)concat=n=\(options.joined.count):v=\(size == nil ? 0 : 1):a=\(withSound ? 1 : 0)\(size == nil ? "" : "[picture]")\(withSound ? "[sound]" : "")")
    }

    /// Runs the picture through the filters and into the file.
    private mutating func mapPicture(_ index: Int, _ filters: [String]) {
        if isJoined {
            graph.append("[picture]\(filters.joined(separator: ","))[v]")
            output += ["-map", "[v]"]
        } else {
            output += ["-map", "0:\(index)", "-vf", filters.joined(separator: ",")]
        }
    }

    // MARK: Video

    private mutating func addVideo(_ video: VideoStream, copies: Bool) throws -> PixelSize {
        if copies {
            output += ["-map", "0:\(video.index)"]
            guard format.holdsVideo(video.codec) else { throw ConversionFailure.containerCannotHold(codec: video.codec, format: format) }
            output += ["-c:v", "copy"] + appleTag(video.codec)
            return video.size
        }
        let wanted = settings.video
        let limits = [wanted.maxShortSide, attempt?.shortSide].compactMap { $0 }
        let crop = isJoined ? nil : options.crop
        let whole = crop?.size(in: video.size) ?? video.size
        let upright = CommandPlanner.filmSize(of: whole, maxShortSide: limits.min(), codec: wanted.codec)
        let size = CommandPlanner.outputSize(of: upright, maxShortSide: nil, rotation: wanted.rotation)
        // Slower than the original there are fewer pictures a second, faster never more.
        let frameRate = min(video.frameRate * min(1, speed), wanted.maxFrameRate ?? .infinity)
        let takesHDR = wanted.codec == .hevc || wanted.codec == .av1 || wanted.codec == .proRes
        let toSDR = video.isHDR && !(wanted.keepsHDR && takesHDR)
        let deep = video.bitDepth > 8 && takesHDR && !toSDR

        var filters: [String] = []
        if isJoined {
            join(size: upright, frameRate: frameRate / speed, toSDR: toSDR || !video.isHDR, withSound: joinsSound)
        } else {
            if video.isInterlaced { filters.append("bwdif=mode=send_frame") }
            // Counted before the change of speed.
            if frameRate / speed < video.frameRate - 0.01 { filters.append("fps=\(Self.rate(frameRate / speed))") }
            if let crop { filters.append(Self.crop(crop)) }
            if crop != nil || upright != video.size || !video.hasSquarePixels {
                filters += ["scale=\(upright.width):\(upright.height):flags=lanczos", "setsar=1"]
            }
        }
        // Where subtitles are drawn on each part, it is turned before that.
        if subtitleFile == nil { filters += turn }
        if toSDR, !isJoined { filters += toSDRFilters() }
        if subtitleFile == nil, let subtitles = options.subtitles, case .burned(let style) = subtitles.mode { filters += burn(subtitles.file, style: style, from: options.cut?.start) }
        if speed != 1 { filters += [retimed, "fps=\(Self.rate(frameRate))"] }
        filters += extra.videoFilters
        let pixelFormat = switch wanted.codec {
        case .proRes where keepsTransparency: "yuva444p10le"
        case .vp9 where keepsTransparency: "yuva420p"
        case .proRes: "p210le"
        case .hevc where deep: "p010le"
        case .av1 where deep: "yuv420p10le"
        default: "yuv420p"
        }
        filters.append("format=\(pixelFormat)")
        mapPicture(video.index, filters)
        output += encoder(size: size, frameRate: frameRate, deep: deep)
        self.frameRate = frameRate
        return size
    }

    private func encoder(size: PixelSize, frameRate: Double, deep: Bool) -> [String] {
        let video = settings.video
        let bitRate: Int? = attempt?.videoBitRate ?? {
            if case .bitRate(let kilobits) = video.rate { return kilobits * 1000 }
            return nil
        }()
        let quality: VideoQuality = if case .quality(let quality) = video.rate { quality } else { .standard }
        let keyFrames = ["-g", String(CommandPlanner.keyFrameInterval(frameRate))]
        switch video.codec {
        case .h264, .hevc:
            let name = CommandPlanner.ffmpegName(video.codec)
            var arguments = ["-c:v", "\(name)_videotoolbox", "-allow_sw", "1"]
            if let bitRate {
                arguments += ["-b:v", String(bitRate)]
            } else if chip == .appleSilicon {
                arguments += ["-q:v", String(EncoderTable.videoToolboxQuality(quality))]
            } else {
                arguments += ["-b:v", "\(EncoderTable.bitRate(quality, codec: video.codec, size: size, frameRate: frameRate))k"]
            }
            if deep { arguments += ["-profile:v", "main10"] }
            return arguments + keyFrames + appleTag(name)
        case .av1:
            return ["-c:v", "libsvtav1", "-preset", "8"] + (bitRate.map { ["-b:v", String($0)] } ?? ["-crf", String(EncoderTable.av1(quality))]) + keyFrames
        case .vp9:
            // One thread for each column of the picture, and row threads within them.
            return ["-c:v", "libvpx-vp9", "-deadline", "good", "-cpu-used", "4", "-row-mt", "1", "-tile-columns", "2"]
                + (bitRate.map { ["-b:v", String($0)] } ?? ["-crf", String(EncoderTable.vp9(quality)), "-b:v", "0"]) + keyFrames
                // It has no such frames for what is see-through.
                + (keepsTransparency ? ["-auto-alt-ref", "0"] : [])
        case .mpeg4:
            // Under the name old players look for.
            return ["-c:v", "mpeg4", "-tag:v", "XVID"] + (bitRate.map { ["-b:v", String($0)] } ?? ["-q:v", String(EncoderTable.mpeg4(quality))]) + keyFrames
        case .proRes where video.keepsTransparency == true:
            // ffmpeg's own: the Mac's encoder gets soft edges wrong.
            return ["-c:v", "prores_ks", "-profile:v", "4", "-vendor", "apl0"]
        case .proRes:
            // Apple's own: several times as fast as ffmpeg's, and in hardware where the chip has it.
            return ["-c:v", "prores_videotoolbox", "-allow_sw", "1", "-profile:v", String(EncoderTable.proRes(quality))]
        case .copy:
            return ["-c:v", "copy"]
        }
    }

    /// QuickTime plays HEVC only under this name.
    private func appleTag(_ codec: String) -> [String] { codec == "hevc" && format.isMP4Family ? ["-tag:v", "hvc1"] : [] }

    private var turn: [String] {
        switch settings.video.rotation { case 90: ["transpose=clock"]; case 180: ["hflip", "vflip"]; case 270: ["transpose=cclock"]; default: [] }
    }

    private var retimed: String { "setpts=PTS/\(CommandPlanner.seconds(speed))" }

    /// In shares, since the picture may have pixels that aren't square; even, as the encoders ask for.
    private static func crop(_ area: CropArea) -> String {
        let side = { (name: String, share: Double) in "2*floor(\(name)*\(CommandPlanner.seconds(share))/2+0.01)" }
        return "crop=\(side("iw", area.width)):\(side("ih", area.height)):iw*\(CommandPlanner.seconds(area.x)):ih*\(CommandPlanner.seconds(area.y))"
    }

    /// HDR to ordinary colour by the graphics processor, as macOS does it itself.
    private mutating func toSDRFilters() -> [String] {
        needsGraphics = true
        return ["format=p010le", "hwupload", "scale_vt=color_matrix=bt709:color_primaries=bt709:color_transfer=bt709", "hwdownload", "format=p010le"]
    }

    private mutating func burn(_ file: URL, style: SubtitleStyle, from start: Double?) -> [String] {
        subtitleFile = file
        // The font's name is the only free text; what would end the value or the filter is left out.
        let font = style.fontName.filter { !"',:;[]\\=%".contains($0) }
        let look = "FontName=\(font),FontSize=\(style.fontSize),Alignment=\(style.position == .bottom ? 2 : 8)"
        let filter = "subtitles=filename=\(CommandPlanner.subtitleName(for: file)):force_style='\(look)'"
        // The subtitles count from the start of the file, the frames from the start of the cut.
        guard let start, start > 0 else { return [filter] }
        return ["setpts=PTS+\(CommandPlanner.seconds(start))/TB", filter, "setpts=PTS-\(CommandPlanner.seconds(start))/TB"]
    }

    private static func rate(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : CommandPlanner.seconds(value)
    }

    private mutating func addAnimation(_ video: VideoStream) -> PixelSize {
        let animation = settings.animation
        let crop = isJoined ? nil : options.crop
        let size = CommandPlanner.animationSize(of: crop?.size(in: video.size) ?? video.size, maxLongSide: animation.maxLongSide)
        let frameRate = min(animation.frameRate, video.frameRate * min(1, speed))
        var filters: [String] = []
        if isJoined {
            join(size: size, frameRate: frameRate / speed, toSDR: true, withSound: false)
        } else {
            filters += CommandPlanner.colors(of: video)
            if video.isInterlaced { filters.append("bwdif=mode=send_frame") }
            if frameRate / speed < video.frameRate - 0.01 { filters.append("fps=\(Self.rate(frameRate / speed))") }
            if let crop { filters.append(Self.crop(crop)) }
            filters += ["scale=\(size.width):\(size.height):flags=lanczos", "setsar=1"]
            if video.isHDR { filters += toSDRFilters() + ["format=yuv420p"] }
        }
        if speed != 1 { filters += [retimed, "fps=\(Self.rate(frameRate))"] }
        filters += extra.videoFilters
        if format == .gif {
            // The 256 colours are picked from the clip itself.
            graph.append("\(isJoined ? "[picture]" : "[0:\(video.index)]")\((filters + ["split"]).joined(separator: ","))[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle")
        } else {
            // WebP has no label for its colours: they are always BT.601.
            mapPicture(video.index, filters + (format == .apng ? ["scale", "format=\(video.hasAlpha ? "rgba" : "rgb24")", "setparams=color_trc=iec61966-2-1"] : [ColorRules.webP]))
            output += animationEncoder
        }
        output += endless
        return size
    }

    private var animationEncoder: [String] { format == .apng ? ["-c:v", "apng"] : ["-c:v", "libwebp_anim", "-quality", "75", "-compression_level", "4"] }
    private var endless: [String] { format == .apng ? ["-plays", "0"] : ["-loop", "0"] }

    // MARK: Many pictures as one film

    /// The pictures come as frames of one size through the standard input: ffmpeg never sees their files.
    private mutating func addFrames(_ shape: FrameShape, rate: Double) {
        inputs += [
            "-protocol_whitelist", "file,pipe,fd", "-f", "rawvideo", "-pixel_format", shape.pixels.rawValue, "-video_size", "\(shape.size.width)x\(shape.size.height)",
            "-framerate", Self.rate(rate), "-i", "pipe:0",
        ]
        inputCount += 1
        frames = shape
    }

    /// Evens out the brightness over ten pictures, about a third of a second.
    private var smoothing: [String] { options.sequence?.settings.smoothsBrightness == true ? ["deflicker=mode=pm:size=10"] : [] }

    private mutating func addPictures(_ video: VideoStream) throws -> PixelSize {
        let wanted = settings.video, isTransparent = keepsTransparency
        let upright = CommandPlanner.fitted(CommandPlanner.outputSize(of: video.size, maxShortSide: wanted.maxShortSide), to: wanted.codec)
        let shape = FrameShape(size: upright, pixels: wanted.codec == .proRes || isTransparent ? .bgra : .nv12, keepsAlpha: isTransparent, fills: options.sequence?.settings.fillsFrame == true)
        let rate = CommandPlanner.pictureRate(video.frameRate, settings: settings)
        addFrames(shape, rate: rate)

        let pixelFormat = switch wanted.codec {
        case .proRes: isTransparent ? "yuva444p10le" : "p210le"
        case .h264, .hevc: "nv12"
        case .vp9 where isTransparent: "yuva420p"
        default: "yuv420p"
        }
        var filters = ColorRules.film(from: shape.pixels, to: pixelFormat) + smoothing
        // A few pictures a second are held rather than written that seldom: many players stumble over such films.
        let frameRate = rate < 24 ? min(30, wanted.maxFrameRate ?? 30) : rate
        if frameRate > rate { filters.append("fps=\(Self.rate(frameRate))") }
        filters += turn
        if let subtitles = options.subtitles, case .burned(let style) = subtitles.mode { filters += burn(subtitles.file, style: style, from: nil) }
        filters += extra.videoFilters + ["format=\(pixelFormat)"]
        mapPicture(0, filters)
        let size = CommandPlanner.outputSize(of: upright, maxShortSide: nil, rotation: wanted.rotation)
        output += encoder(size: size, frameRate: frameRate, deep: false)
        self.frameRate = frameRate
        frameCount = Int((Double(info.pictureCount ?? 0) * frameRate / rate).rounded())
        return size
    }

    // MARK: One picture as a film

    /// The picture is read and made ready once, and the same frame goes to the encoder for as long as the sound lasts.
    private mutating func addStill(_ still: StillPicture) -> PixelSize {
        let wanted = settings.video, rate = min(CommandPlanner.stillFrameRate, wanted.maxFrameRate ?? .infinity)
        let upright = CommandPlanner.filmSize(of: still.size, maxShortSide: wanted.maxShortSide, codec: wanted.codec)
        let size = CommandPlanner.outputSize(of: upright, maxShortSide: nil, rotation: wanted.rotation)
        picture = still.file
        if still.file == nil { addInput(source, start: nil, duration: nil) } else { addPictureInput() }
        let pixelFormat = switch wanted.codec { case .proRes: "p210le"; case .h264, .hevc: "nv12"; default: "yuv420p" }
        var filters = ["scale=\(upright.width):\(upright.height):flags=lanczos", "setsar=1", "format=rgb24"] + ColorRules.film(from: .bgra, to: pixelFormat) + turn
        filters += ["loop=loop=-1:size=1:start=0", "setpts=N/(\(Self.rate(rate))*TB)", "fps=\(Self.rate(rate))"]
        if let subtitles = options.subtitles, case .burned(let style) = subtitles.mode { filters += burn(subtitles.file, style: style, from: options.cut?.start) }
        filters += extra.videoFilters + ["format=\(pixelFormat)"]
        output += ["-map", still.file == nil ? "1:\(info.coverIndex ?? 0)" : "1:0", "-vf", filters.joined(separator: ",")]
        // A song's own cover would stay a cover.
        output += encoder(size: size, frameRate: rate, deep: false) + ["-disposition:v:0", "default", "-shortest"]
        if let duration { output += ["-t", CommandPlanner.seconds(duration)] }
        frameRate = rate
        return size
    }

    private mutating func addPictureInput() {
        inputs += ["-protocol_whitelist", "file,pipe,fd", "-i", CommandPlanner.pictureName(format)]
        inputCount += 1
    }

    private mutating func addMovingPictures(_ video: VideoStream) -> PixelSize {
        let size = CommandPlanner.animationSize(of: video.size, maxLongSide: settings.animation.maxLongSide)
        addFrames(FrameShape(size: size, pixels: .bgra, keepsAlpha: true, fills: options.sequence?.settings.fillsFrame == true), rate: CommandPlanner.pictureRate(video.frameRate, settings: settings))
        frameCount = info.pictureCount
        // Brightness is evened out in the colours of video, where it stands by itself.
        let smoothed = smoothing.isEmpty ? [] : ColorRules.film(from: .bgra, to: "yuva444p") + smoothing
        switch format {
        case .gif:
            graph.append("[0:0]\((smoothed + extra.videoFilters + ["split"]).joined(separator: ","))[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle")
        case .apng:
            mapPicture(0, smoothed + extra.videoFilters + ["scale", "format=rgba"])
            output += animationEncoder
        default:
            mapPicture(0, smoothed + extra.videoFilters + [ColorRules.webP, "format=yuva420p"])
            output += animationEncoder
        }
        output += endless
        return size
    }

    // MARK: Sound

    /// Whether the sounds of the joined files go in; another file's sound takes their place.
    private var joinsSound: Bool {
        if case .replace = options.audio { return false }
        return options.audio != .none && !info.audio.isEmpty
    }

    private mutating func addSound(copiesVideo: Bool) throws {
        switch options.audio {
        case .none:
            break
        case .replace(let file):
            // As long as the picture and no longer; the new sound starts where the picture does, at its own speed.
            addInput(file, start: nil, duration: options.cut == nil ? nil : duration)
            output += ["-map", "\(inputCount - 1):a:0"] + encodeSound(nil, position: 0)
            if let duration { output += ["-t", CommandPlanner.seconds(duration)] }
        case _ where isJoined:
            guard joinsSound else { break }
            output += ["-map", mapJoinedSound()] + encodeSound(info.audio.first, position: 0)
        case .all:
            for (position, track) in info.audio.enumerated() { addTrack(track, map: "0:\(track.index)", position: position, copiesVideo: copiesVideo) }
        case .track(let index):
            guard let track = info.audio.first(where: { $0.index == index }) else { throw ConversionFailure.noAudio }
            addTrack(track, map: "0:\(index)", position: 0, copiesVideo: copiesVideo)
        }
    }

    /// The joined sound at the speed asked for and with the filters asked for: no filter can be added to it once it has left the graph.
    private mutating func mapJoinedSound() -> String {
        let filters = tempo + extra.audioFilters
        guard !filters.isEmpty else { return "[sound]" }
        graph.append("[sound]\(filters.joined(separator: ","))[s]")
        return "[s]"
    }

    /// `atempo` halves at most, and above double it leaves out sound rather than blend it.
    private var tempo: [String] {
        guard speed != 1 else { return [] }
        var left = speed, steps: [Double] = []
        while left > 2 { steps.append(2); left /= 2 }
        while left < 0.5 { steps.append(0.5); left /= 0.5 }
        return (steps + [left]).map { "atempo=\(CommandPlanner.seconds($0))" }
    }

    private func level(_ sound: SoundSource) -> String? {
        settings.audio.loudness.flatMap { target in loudness[sound]?.filter(to: target) }
    }

    private mutating func addTrack(_ track: AudioStream, map: String, position: Int, copiesVideo: Bool) {
        output += ["-map", map]
        output += keepsTrack(track, copiesVideo: copiesVideo) ? ["-c:a:\(position)", "copy"] : encodeSound(track, position: position)
    }

    private func keepsTrack(_ track: AudioStream, copiesVideo: Bool) -> Bool {
        let wanted = settings.audio
        guard attempt == nil, wanted.loudness == nil, speed == 1, extra.audioFilters.isEmpty, format.holdsAudio(track.codec), options.cut?.mode != .exact else { return false }
        if settings.video.codec == .copy { return true }
        guard !extra.needsEncoding, track.channels <= wanted.channels ?? .max, wanted.sampleRate == nil || wanted.sampleRate == track.sampleRate else { return false }
        if settings.video.codec == .proRes { return track.codec.hasPrefix("pcm_") }
        guard track.codec == format.audioCodec, track.channels <= CommandPlanner.mostChannels(settings, attempt: nil) else { return false }
        // Encoding a small track again only makes it worse.
        guard let has = track.bitRate, let limit = wanted.bitRate else { return copiesVideo }
        return copiesVideo || has <= limit * 1150 * max(1, track.channels / 2)
    }

    /// `track` is nil when nothing is known about the sound.
    private func encodeSound(_ track: AudioStream?, position: Int) -> [String] {
        let codec = ":a:\(position)"
        if settings.video.codec == .proRes { return ["-c\(codec)", (track?.bitDepth ?? 16) > 16 ? "pcm_s24le" : "pcm_s16le"] + mixing(track, codec) }
        let encoder = switch format { case .webm: "libopus"; case .avi: "libmp3lame"; default: "aac_at" }
        return ["-c\(codec)", encoder, "-b\(codec)", bitRate(track)] + mixing(track, codec, for: encoder, limit: 48_000)
    }

    private func bitRate(_ track: AudioStream?) -> String {
        let stereo = attempt?.audioKilobits ?? settings.audio.bitRate ?? 192
        let channels = min(track?.channels ?? 2, CommandPlanner.mostChannels(settings, attempt: attempt))
        return "\(channels == 1 ? max(32, stereo / 2) : channels > 2 ? stereo * 2 : stereo)k"
    }

    private func mixing(_ track: AudioStream?, _ codec: String, for encoder: String = "", limit: Int = .max) -> [String] {
        var arguments: [String] = [], filters: [String] = []
        // Dolby Digital has three rates, and Opus one.
        let isOpus = format == .webm || format == .opus, isAC3 = format == .ac3
        let most = CommandPlanner.mostChannels(settings, attempt: attempt), mixesDown = track.map { $0.channels > most } ?? false
        var isLevelled = false
        if !isJoined || track == nil {
            let sound: SoundSource = if let track { CommandPlanner.sound(track, of: source, settings: settings, cut: options.cut, attempt: attempt) } else if case .replace(let file) = options.audio { CommandPlanner.replacing(file) } else { CommandPlanner.replacing(source) }
            if let level = level(sound) {
                // Mixed down first: the loudness is that of what is heard.
                filters += [mixesDown ? CommandPlanner.mixed(to: most) : nil, level].compactMap { $0 }
                isLevelled = true
            }
            // Another file's sound keeps its own speed.
            if track != nil { filters += tempo }
            filters += extra.audioFilters
        }
        if mixesDown { arguments += ["-ac\(codec)", String(most)] }
        // The Mac's AAC and Apple Lossless have no 7.1 with speakers at the sides, nor 2.1 or 3.1, and of what they have ffmpeg picks one
        // without the subwoofer. 5.1 keeps it, and each of the two has a name of its own for that.
        else if let wide = ["aac_at": "5.1(side)", "alac": "5.1"][encoder], let track, ["2.1", "3.1", "7.1"].contains(track.layout ?? (track.channels == 8 ? "7.1" : "")) {
            arguments += ["-ch_layout\(codec)", wide]
        }
        // Opus names its surround layouts differently from most films.
        else if isOpus, (track?.channels ?? 2) > 2, !isJoined { filters.append("aformat=channel_layouts=5.1|7.1|stereo") }
        if !filters.isEmpty { arguments += ["-filter\(codec)", filters.joined(separator: ",")] }
        // The only rate of a CD's or a film's that Opus takes.
        let rate = isOpus || isAC3 && ![48_000, 44_100, 32_000].contains(settings.audio.sampleRate ?? track?.sampleRate ?? 0) ? 48_000 : settings.audio.sampleRate ?? track.map { min($0.sampleRate, limit) }
        // `loudnorm` may hand on 192 kHz.
        if let rate = rate ?? (isLevelled ? 48_000 : nil), rate != track?.sampleRate || isLevelled { arguments += ["-ar\(codec)", String(min(rate, limit))] }
        return arguments
    }

    private mutating func addAudioFile() throws {
        guard let track = CommandPlanner.track(info, options: options) else { throw ConversionFailure.noAudio }
        if isJoined {
            join(size: nil, frameRate: 0, toSDR: false, withSound: true)
            output += ["-map", mapJoinedSound()]
        } else {
            output += ["-map", "0:\(track.index)"]
        }
        addCover()
        // Left to itself, ffmpeg writes no names into one.
        if format == .aiff { output += ["-write_id3v2", "1"] }
        if format == .m4r, let duration { output += ["-t", CommandPlanner.seconds(duration)] }
        if CommandPlanner.keepsSound(info, settings: settings, options: options) { output += ["-c:a", "copy"]; return }
        let isDeep = track.bitDepth > 16
        switch format {
        case .m4r: output += ["-c:a", "aac_at", "-b:a", bitRate(track)] + mixing(track, ":a", limit: 48_000)
        case .ogg: output += ["-c:a", "libvorbis", "-q:a", EncoderTable.vorbis(settings.audio.bitRate ?? 192)] + mixing(track, ":a", limit: 48_000)
        case .ac3: output += ["-c:a", "ac3", "-b:a", bitRate(track)] + mixing(track, ":a")
        case .wavpack: output += ["-c:a", "wavpack"] + (isDeep ? [] : ["-sample_fmt", "s16p"]) + mixing(track, ":a")
        case .mp3: output += ["-c:a", "libmp3lame", "-b:a", bitRate(track)] + mixing(track, ":a", limit: 48_000)
        case .m4a: output += ["-c:a", "aac_at", "-b:a", bitRate(track)] + mixing(track, ":a", for: "aac_at", limit: 48_000)
        case .opus: output += ["-c:a", "libopus", "-b:a", bitRate(track)] + mixing(track, ":a")
        case .flac: output += ["-c:a", "flac"] + (isDeep ? [] : ["-sample_fmt", "s16"]) + mixing(track, ":a")
        case .alac: output += ["-c:a", "alac"] + (isDeep ? [] : ["-sample_fmt", "s16p"]) + mixing(track, ":a", for: "alac")
        case .wav: output += ["-c:a", isDeep ? "pcm_s24le" : "pcm_s16le"] + mixing(track, ":a")
        case .aiff: output += ["-c:a", isDeep ? "pcm_s24be" : "pcm_s16be"] + mixing(track, ":a")
        default: break
        }
    }

    /// The song's own cover, or the one chosen for it.
    private mutating func addCover() {
        guard format.holdsCover else { return }
        switch options.cover {
        case .none?: return
        case .replace(let file)?:
            picture = file
            addPictureInput()
            output += ["-map", "\(inputCount - 1):0", "-metadata:s:v:0", "comment=Cover (front)"]
        case nil:
            guard let cover = info.coverIndex else { return }
            // A jump to the start of the cut would pass over it.
            if options.cut != nil { addInput(source, start: nil, duration: nil) }
            output += ["-map", "\(options.cut == nil ? 0 : inputCount - 1):\(cover)"]
        }
        output += ["-c:v", "copy", "-disposition:v:0", "attached_pic"]
    }

    // MARK: Details

    /// When, where and with what it was recorded. Left to itself, ffmpeg drops the day.
    private mutating func addDetails() {
        guard !isSequence, options.still == nil else { return }
        guard settings.video.keepsDetails != false else { output += ["-map_metadata", "-1"]; return }
        output += ["-map_metadata", "0"]
        guard let recording = info.recording else { return }
        // Phones write the day of the recording beside that of the file, which may be a later one.
        var details = [("creation_time", recording.date)]
        // These files have names of their own for the rest. For the camera MP4 has none that macOS reads.
        if [.mp4, .mov].contains(format) {
            // Without a language macOS passes over the place in an MP4, and ffmpeg takes the language from the second name.
            details += [("location", recording.place), ("location-eng", recording.place)]
        }
        if format == .mov { details += [("make", recording.make), ("model", recording.model)] }
        for case (let name, let value?) in details { output += ["-metadata", "\(name)=\(value)"] }
    }

    // MARK: Subtitles

    /// The file's own text subtitles stay, in the form the new container has for them; pictures of text only where it holds them.
    private mutating func addSubtitles() {
        var position = 0
        for stream in info.subtitles {
            guard let codec = subtitleCodec(from: stream.codec, isText: stream.isText) else { continue }
            output += ["-map", "0:\(stream.index)", "-c:s:\(position)", codec] + retimedSubtitle(position)
            position += 1
        }
        // The fonts they are written in.
        if format == .mkv, position > 0, attempt == nil { output += ["-map", "0:t?", "-c:t", "copy"] }
        guard let added = options.subtitles, case .track = added.mode else { return }
        addSubtitleInput(added.file, cut: options.cut)
        let source = ["ass", "ssa"].contains(added.file.pathExtension.lowercased()) ? "ass" : added.file.pathExtension.lowercased() == "vtt" ? "webvtt" : "subrip"
        output += ["-map", "\(inputCount - 1):0", "-c:s:\(position)", subtitleCodec(from: source, isText: true) ?? "copy"] + retimedSubtitle(position)
        if let language = added.language { output += ["-metadata:s:s:\(position)", "language=\(language)"] }
        output += ["-disposition:s:\(position)", "default"]
    }

    private mutating func addSubtitleInput(_ file: URL, cut: TimeRangeCut?) {
        subtitleFile = file
        addInput(URL(fileURLWithPath: file.path), named: CommandPlanner.subtitleName(for: file), start: cut?.start, duration: cut?.duration)
    }

    /// No filter reaches a subtitle track: its times are changed on the way into the file.
    private func retimedSubtitle(_ position: Int) -> [String] {
        speed == 1 ? [] : ["-bsf:s:\(position)", "setts=ts=TS/\(CommandPlanner.seconds(speed)):duration=DURATION/\(CommandPlanner.seconds(speed))"]
    }

    private func subtitleCodec(from codec: String, isText: Bool) -> String? {
        CommandPlanner.subtitleCodec(from: codec, isText: isText, in: format, isUnderSize: attempt != nil)
    }
}
