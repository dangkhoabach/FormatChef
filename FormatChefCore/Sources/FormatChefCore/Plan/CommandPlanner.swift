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
    /// A subtitle file ffmpeg reads by the name `CommandPlanner.burnedSubtitleName(for:)` in the folder it
    /// runs in: a path of the user's would have to be escaped three times over inside a filter.
    public var burnedSubtitles: URL?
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
        chip: EncoderChip = .current, attempt: Attempt? = nil
    ) throws -> CommandPlan {
        var command = Command(source: source, info: info, settings: settings, options: options, chip: chip, attempt: attempt)
        return try command.build()
    }

    /// A few seconds of the picture alone, encoded the same way, to see how large the whole would be.
    public static func samplePlan(
        source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions = FileOptions(),
        at start: Double, duration: Double, chip: EncoderChip = .current, attempt: Attempt? = nil
    ) throws -> CommandPlan {
        var options = options
        options.audio = .none
        options.cut = TimeRangeCut(start: start, end: start + duration, mode: .exact)
        if case .track = options.subtitles?.mode { options.subtitles = nil }
        var settings = settings
        // What would be kept as it is needs no sample; what is sampled must be encoded.
        settings.video.keepsMatchingVideo = false
        var info = info
        info.subtitles = []
        return try plan(source: source, info: info, settings: settings, options: options, chip: chip, attempt: attempt)
    }

    public static func burnedSubtitleName(for file: URL) -> String { "subtitles." + file.pathExtension.lowercased() }

    // MARK: - The picture

    /// The size to write: at most `maxShortSide` on the short side, never larger than the picture, and even, which
    /// the encoders ask for.
    public static func outputSize(of size: PixelSize, maxShortSide: Int?, rotation: Int = 0) -> PixelSize {
        let scale = min(1, Double(maxShortSide ?? size.shortSide) / Double(max(size.shortSide, 1)))
        let even = { (side: Int) in max(2, min(side / 2, Int((Double(side) * scale / 2).rounded())) * 2) }
        let fitted = PixelSize(even(size.width), even(size.height))
        return rotation % 180 == 90 ? PixelSize(fitted.height, fitted.width) : fitted
    }

    static func animationSize(of size: PixelSize, maxLongSide: Int) -> PixelSize {
        let scale = min(1, Double(maxLongSide) / Double(max(size.longSide, 1)))
        return PixelSize(max(1, Int((Double(size.width) * scale).rounded())), max(1, Int((Double(size.height) * scale).rounded())))
    }

    /// Whether the picture can go in as it is: asked for, or already all that the settings want.
    public static func keepsVideo(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Bool {
        guard let video = info.video, settings.format.family == .video else { return false }
        let wanted = settings.video
        if wanted.codec == .copy || options.cut?.mode == .fast { return true }
        if case .burned = options.subtitles?.mode { return false }
        guard wanted.keepsMatchingVideo, case .quality = wanted.rate, options.cut == nil, wanted.rotation == 0,
              settings.format.holdsVideo(video.codec), video.codec == ffmpegName(wanted.codec),
              ["yuv420p", "yuvj420p"].contains(video.pixelFormat), !video.isInterlaced, !video.isHDR, video.hasSquarePixels
        else { return false }
        return video.size.shortSide <= wanted.maxShortSide ?? .max && video.frameRate <= (wanted.maxFrameRate ?? .infinity) + 0.01
    }

    static func ffmpegName(_ codec: VideoCodec) -> String {
        switch codec { case .h264: "h264"; case .hevc: "hevc"; case .av1: "av1"; case .vp9: "vp9"; case .proRes: "prores"; case .copy: "" }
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

    private var inputs: [String] = []
    private var inputCount = 0
    private var output: [String] = []
    private var needsGraphics = false
    private var frameRate: Double?
    private var burned: URL?

    init(source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions, chip: EncoderChip, attempt: CommandPlanner.Attempt?) {
        self.source = source
        self.info = info
        self.settings = settings
        self.options = options
        self.chip = chip
        self.attempt = attempt
    }

    private var format: OutputFormat { settings.format }
    private var duration: Double? { options.cut?.duration ?? info.duration }

    mutating func build() throws -> CommandPlan {
        addInput(source, start: options.cut?.start)
        var size: PixelSize?
        var copies = false
        switch format.family {
        case .video:
            guard let video = info.video else { throw ConversionFailure.noVideo }
            copies = CommandPlanner.keepsVideo(info, settings: settings, options: options)
            size = try addVideo(video, copies: copies)
            try addSound(copiesVideo: copies)
            try addSubtitles()
        case .animation:
            guard let video = info.video else { throw ConversionFailure.noVideo }
            size = addAnimation(video)
        case .audio:
            try addAudioFile()
        case .image:
            // Pictures go through ImageIO, not ffmpeg.
            throw ConversionFailure.noVideo
        }
        if format.isMP4Family { output += ["-movflags", "+faststart"] }

        var arguments = ["-nostdin", "-hide_banner", "-y"]
        if needsGraphics { arguments += ["-init_hw_device", "videotoolbox=gpu", "-filter_hw_device", "gpu"] }
        arguments += inputs + output + ["-nostats", "-progress", "pipe:1", "-f", format.muxer]
        return CommandPlan(
            arguments: arguments, encodesVideo: size != nil && !copies, copiesVideo: copies,
            duration: duration, outputSize: size, frameRate: frameRate, burnedSubtitles: burned
        )
    }

    private mutating func addInput(_ file: URL, start: Double?) {
        if let start { inputs += ["-ss", CommandPlanner.seconds(start)] }
        if let cut = options.cut { inputs += ["-t", CommandPlanner.seconds(cut.duration)] }
        // Files only, and time stamps for the containers (AVI) that leave them out.
        inputs += ["-protocol_whitelist", "file,pipe,fd", "-fflags", "+genpts", "-i", file.path]
        inputCount += 1
    }

    // MARK: Video

    private mutating func addVideo(_ video: VideoStream, copies: Bool) throws -> PixelSize {
        output += ["-map", "0:\(video.index)"]
        if copies {
            guard format.holdsVideo(video.codec) else { throw ConversionFailure.containerCannotHold(codec: video.codec, format: format) }
            output += ["-c:v", "copy"] + appleTag(video.codec)
            return video.size
        }
        let wanted = settings.video
        let limits = [wanted.maxShortSide, attempt?.shortSide].compactMap { $0 }
        let upright = CommandPlanner.outputSize(of: video.size, maxShortSide: limits.min())
        let size = CommandPlanner.outputSize(of: video.size, maxShortSide: limits.min(), rotation: wanted.rotation)
        let frameRate = min(video.frameRate, wanted.maxFrameRate ?? .infinity)
        let takesHDR = wanted.codec == .hevc || wanted.codec == .av1 || wanted.codec == .proRes
        let toSDR = video.isHDR && !(wanted.keepsHDR && takesHDR)
        let deep = video.bitDepth > 8 && takesHDR && !toSDR

        var filters: [String] = []
        if video.isInterlaced { filters.append("bwdif=mode=send_frame") }
        if frameRate < video.frameRate - 0.01 { filters.append("fps=\(Self.rate(frameRate))") }
        if upright != video.size || !video.hasSquarePixels {
            filters += ["scale=\(upright.width):\(upright.height):flags=lanczos", "setsar=1"]
        }
        switch wanted.rotation {
        case 90: filters.append("transpose=clock")
        case 180: filters += ["hflip", "vflip"]
        case 270: filters.append("transpose=cclock")
        default: break
        }
        if toSDR { filters += toSDRFilters() }
        if let subtitles = options.subtitles, case .burned(let style) = subtitles.mode { filters += burn(subtitles.file, style: style) }
        let pixelFormat = switch wanted.codec {
        case .proRes: "p210le"
        case .hevc where deep: "p010le"
        case .av1 where deep: "yuv420p10le"
        default: "yuv420p"
        }
        filters.append("format=\(pixelFormat)")
        output += ["-vf", filters.joined(separator: ",")]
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
        case .proRes:
            // Apple's own: several times as fast as ffmpeg's, and in hardware where the chip has it.
            return ["-c:v", "prores_videotoolbox", "-allow_sw", "1", "-profile:v", String(EncoderTable.proRes(quality))]
        case .copy:
            return ["-c:v", "copy"]
        }
    }

    /// QuickTime plays HEVC only under this name.
    private func appleTag(_ codec: String) -> [String] { codec == "hevc" && format.isMP4Family ? ["-tag:v", "hvc1"] : [] }

    /// HDR to ordinary colour by the graphics processor, as macOS does it itself.
    private mutating func toSDRFilters() -> [String] {
        needsGraphics = true
        return ["format=p010le", "hwupload", "scale_vt=color_matrix=bt709:color_primaries=bt709:color_transfer=bt709", "hwdownload", "format=p010le"]
    }

    private mutating func burn(_ file: URL, style: SubtitleStyle) -> [String] {
        burned = file
        // The font's name is the only free text; what would end the value or the filter is left out.
        let font = style.fontName.filter { !"',:;[]\\=%".contains($0) }
        let look = "FontName=\(font),FontSize=\(style.fontSize),Alignment=\(style.position == .bottom ? 2 : 8)"
        let filter = "subtitles=filename=\(CommandPlanner.burnedSubtitleName(for: file)):force_style='\(look)'"
        // The subtitles count from the start of the file, the frames from the start of the cut.
        guard let start = options.cut?.start, start > 0 else { return [filter] }
        return ["setpts=PTS+\(CommandPlanner.seconds(start))/TB", filter, "setpts=PTS-\(CommandPlanner.seconds(start))/TB"]
    }

    private static func rate(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : CommandPlanner.seconds(value)
    }

    private mutating func addAnimation(_ video: VideoStream) -> PixelSize {
        let animation = settings.animation
        let size = CommandPlanner.animationSize(of: video.size, maxLongSide: animation.maxLongSide)
        var filters: [String] = []
        if video.isInterlaced { filters.append("bwdif=mode=send_frame") }
        if animation.frameRate < video.frameRate - 0.01 { filters.append("fps=\(Self.rate(animation.frameRate))") }
        filters += ["scale=\(size.width):\(size.height):flags=lanczos", "setsar=1"]
        if video.isHDR { filters += toSDRFilters() + ["format=yuv420p"] }
        let chain = filters.joined(separator: ",")
        if format == .gif {
            // The 256 colours are picked from the clip itself.
            output += ["-filter_complex", "[0:\(video.index)]\(chain),split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle"]
        } else {
            output += ["-map", "0:\(video.index)", "-vf", chain, "-c:v", "libwebp_anim", "-quality", "75", "-compression_level", "4"]
        }
        output += ["-loop", "0"]
        return size
    }

    // MARK: Sound

    private mutating func addSound(copiesVideo: Bool) throws {
        switch options.audio {
        case .none:
            break
        case .all:
            for (position, track) in info.audio.enumerated() { addTrack(track, map: "0:\(track.index)", position: position, copiesVideo: copiesVideo) }
        case .track(let index):
            guard let track = info.audio.first(where: { $0.index == index }) else { throw ConversionFailure.noAudio }
            addTrack(track, map: "0:\(index)", position: 0, copiesVideo: copiesVideo)
        case .replace(let file):
            // As long as the picture and no longer; the new sound starts where the picture does.
            addInput(file, start: nil)
            output += ["-map", "\(inputCount - 1):a:0"] + encodeSound(nil, position: 0)
            if let duration { output += ["-t", CommandPlanner.seconds(duration)] }
        }
    }

    private mutating func addTrack(_ track: AudioStream, map: String, position: Int, copiesVideo: Bool) {
        output += ["-map", map]
        output += keepsTrack(track, copiesVideo: copiesVideo) ? ["-c:a:\(position)", "copy"] : encodeSound(track, position: position)
    }

    private func keepsTrack(_ track: AudioStream, copiesVideo: Bool) -> Bool {
        let wanted = settings.audio
        guard attempt == nil, format.holdsAudio(track.codec), options.cut?.mode != .exact else { return false }
        if settings.video.codec == .copy { return true }
        guard track.channels <= wanted.channels ?? .max, wanted.sampleRate == nil || wanted.sampleRate == track.sampleRate else { return false }
        if settings.video.codec == .proRes { return track.codec.hasPrefix("pcm_") }
        guard track.codec == (format == .webm ? "opus" : "aac") else { return false }
        // Encoding a small track again only makes it worse.
        guard let has = track.bitRate, let limit = wanted.bitRate else { return copiesVideo }
        return copiesVideo || has <= limit * 1150 * max(1, track.channels / 2)
    }

    /// `track` is nil when nothing is known about the sound.
    private func encodeSound(_ track: AudioStream?, position: Int) -> [String] {
        let codec = ":a:\(position)"
        if settings.video.codec == .proRes { return ["-c\(codec)", (track?.bitDepth ?? 16) > 16 ? "pcm_s24le" : "pcm_s16le"] + mixing(track, codec) }
        let encoder = format == .webm ? "libopus" : "aac_at"
        return ["-c\(codec)", encoder, "-b\(codec)", bitRate(track)] + mixing(track, codec, limit: 48_000)
    }

    private func bitRate(_ track: AudioStream?) -> String {
        let stereo = attempt?.audioKilobits ?? settings.audio.bitRate ?? 192
        let channels = min(track?.channels ?? 2, settings.audio.channels ?? .max, format == .mp3 ? 2 : .max, attempt == nil ? .max : 2)
        return "\(channels == 1 ? max(32, stereo / 2) : channels > 2 ? stereo * 2 : stereo)k"
    }

    private func mixing(_ track: AudioStream?, _ codec: String, limit: Int = .max) -> [String] {
        var arguments: [String] = []
        let most = min(settings.audio.channels ?? .max, format == .mp3 || attempt != nil ? 2 : .max)
        if let has = track?.channels, has > most { arguments += ["-ac\(codec)", String(most)] }
        // Opus names its surround layouts differently from most films.
        else if format == .webm || format == .opus, (track?.channels ?? 2) > 2 { arguments += ["-filter\(codec)", "aformat=channel_layouts=5.1|7.1|stereo"] }
        let rate = settings.audio.sampleRate ?? track.map { min($0.sampleRate, limit) }
        if let rate, rate != track?.sampleRate { arguments += ["-ar\(codec)", String(min(rate, limit))] }
        return arguments
    }

    private mutating func addAudioFile() throws {
        let track: AudioStream?
        switch options.audio {
        case .track(let index): track = info.audio.first { $0.index == index }
        default: track = info.audio.first
        }
        guard let track else { throw ConversionFailure.noAudio }
        output += ["-map", "0:\(track.index)"]
        if let cover = info.coverIndex, [.mp3, .m4a, .alac, .flac].contains(format), options.cut == nil {
            output += ["-map", "0:\(cover)", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
        }
        let isDeep = track.bitDepth > 16
        switch format {
        case .mp3: output += ["-c:a", "libmp3lame", "-b:a", bitRate(track)] + mixing(track, ":a", limit: 48_000)
        case .m4a: output += ["-c:a", "aac_at", "-b:a", bitRate(track)] + mixing(track, ":a", limit: 48_000)
        case .opus: output += ["-c:a", "libopus", "-b:a", bitRate(track)] + mixing(track, ":a")
        case .flac: output += ["-c:a", "flac"] + (isDeep ? [] : ["-sample_fmt", "s16"]) + mixing(track, ":a")
        case .alac: output += ["-c:a", "alac"] + (isDeep ? [] : ["-sample_fmt", "s16p"]) + mixing(track, ":a")
        case .wav: output += ["-c:a", isDeep ? "pcm_s24le" : "pcm_s16le"] + mixing(track, ":a")
        case .aiff: output += ["-c:a", isDeep ? "pcm_s24be" : "pcm_s16be"] + mixing(track, ":a")
        default: break
        }
    }

    // MARK: Subtitles

    /// The file's own text subtitles stay, in the form the new container has for them; pictures of text only where it holds them.
    private mutating func addSubtitles() throws {
        guard attempt == nil || options.subtitles != nil else { return }
        var position = 0
        for stream in info.subtitles {
            guard let codec = subtitleCodec(from: stream.codec, isText: stream.isText) else { continue }
            output += ["-map", "0:\(stream.index)", "-c:s:\(position)", codec]
            position += 1
        }
        guard let added = options.subtitles, case .track = added.mode else { return }
        addInput(added.file, start: options.cut?.start)
        let source = ["ass", "ssa"].contains(added.file.pathExtension.lowercased()) ? "ass" : added.file.pathExtension.lowercased() == "vtt" ? "webvtt" : "subrip"
        output += ["-map", "\(inputCount - 1):0", "-c:s:\(position)", subtitleCodec(from: source, isText: true) ?? "copy"]
        if let language = added.language { output += ["-metadata:s:s:\(position)", "language=\(language)"] }
        output += ["-disposition:s:\(position)", "default"]
    }

    private func subtitleCodec(from codec: String, isText: Bool) -> String? {
        switch format {
        case .mp4, .mov: isText ? "mov_text" : nil
        case .webm: isText ? "webvtt" : nil
        case .mkv: codec == "mov_text" ? "srt" : "copy"
        default: nil
        }
    }
}
