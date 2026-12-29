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

    public static func burnedSubtitleName(for file: URL) -> String { "subtitles." + file.pathExtension.lowercased() }

    // MARK: - Speed and sound

    /// Times the speed of the original. What is copied as it is, and a picture that doesn't move, keeps its own.
    public static func speed(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Double {
        guard settings.format.family != .image, !keepsVideo(info, settings: settings, options: options) else { return 1 }
        return settings.speed ?? 1
    }

    /// Seconds the new file will last.
    public static func duration(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Double? {
        (options.keptDuration ?? info.duration).map { $0 / speed(info, settings: settings, options: options) }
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
        min(settings.audio.channels ?? .max, settings.format == .mp3 || attempt != nil ? 2 : .max)
    }

    static func mixed(to channels: Int) -> String { "aformat=channel_layouts=\(channels == 1 ? "mono" : "stereo")" }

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

    static func animationSize(of size: PixelSize, maxLongSide: Int) -> PixelSize {
        let scale = min(1, Double(maxLongSide) / Double(max(size.longSide, 1)))
        return PixelSize(max(1, Int((Double(size.width) * scale).rounded())), max(1, Int((Double(size.height) * scale).rounded())))
    }

    /// Whether the picture can go in as it is: asked for, or already all that the settings want.
    public static func keepsVideo(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Bool {
        guard let video = info.video, settings.format.family == .video, options.joined.isEmpty, options.parts == nil else { return false }
        let wanted = settings.video
        if wanted.codec == .copy || options.cut?.mode == .fast { return true }
        if case .burned = options.subtitles?.mode { return false }
        guard wanted.keepsMatchingVideo, case .quality = wanted.rate, options.cut == nil, options.crop == nil, settings.speed ?? 1 == 1, wanted.rotation == 0,
              settings.format.holdsVideo(video.codec), video.codec == ffmpegName(wanted.codec),
              ["yuv420p", "yuvj420p"].contains(video.pixelFormat), !video.isInterlaced, !video.isHDR, video.hasSquarePixels,
              settings.ffmpegArguments == nil || (try? ExtraArguments(settings.ffmpegArguments))?.needsEncoding != true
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
    private var burned: URL?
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

    mutating func build() throws -> CommandPlan {
        do { extra = try ExtraArguments(settings.ffmpegArguments) } catch { throw ConversionFailure.arguments(error) }
        if isJoined {
            for part in options.joined { addInput(part.source, start: part.cut?.start, duration: part.cut?.duration) }
        } else {
            addInput(source, start: options.cut?.start, duration: options.cut?.duration)
        }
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
        // Chapters keep the times of the original.
        if isJoined || speed != 1 { output += ["-map_chapters", "-1"] }

        var arguments = ["-nostdin", "-hide_banner", "-y"]
        if needsGraphics { arguments += ["-init_hw_device", "videotoolbox=gpu", "-filter_hw_device", "gpu"] }
        arguments += inputs + (graph.isEmpty ? [] : ["-filter_complex", graph.joined(separator: ";")]) + output + extra.options + ["-nostats", "-progress", "pipe:1", "-f", format.muxer]
        return CommandPlan(
            arguments: arguments, encodesVideo: size != nil && !copies, copiesVideo: copies,
            duration: duration, outputSize: size, frameRate: frameRate, burnedSubtitles: burned
        )
    }

    private mutating func addInput(_ file: URL, start: Double?, duration: Double?) {
        if let start { inputs += ["-ss", CommandPlanner.seconds(start)] }
        if let duration { inputs += ["-t", CommandPlanner.seconds(duration)] }
        // Files only, and time stamps for the containers (AVI) that leave them out.
        inputs += ["-protocol_whitelist", "file,pipe,fd", "-fflags", "+genpts", "-i", file.path]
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
        let upright = CommandPlanner.outputSize(of: whole, maxShortSide: limits.min())
        let size = CommandPlanner.outputSize(of: whole, maxShortSide: limits.min(), rotation: wanted.rotation)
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
        if burned == nil { filters += turn }
        if toSDR, !isJoined { filters += toSDRFilters() }
        if burned == nil, let subtitles = options.subtitles, case .burned(let style) = subtitles.mode { filters += burn(subtitles.file, style: style, from: options.cut?.start) }
        if speed != 1 { filters += [retimed, "fps=\(Self.rate(frameRate))"] }
        filters += extra.videoFilters
        let pixelFormat = switch wanted.codec {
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
        burned = file
        // The font's name is the only free text; what would end the value or the filter is left out.
        let font = style.fontName.filter { !"',:;[]\\=%".contains($0) }
        let look = "FontName=\(font),FontSize=\(style.fontSize),Alignment=\(style.position == .bottom ? 2 : 8)"
        let filter = "subtitles=filename=\(CommandPlanner.burnedSubtitleName(for: file)):force_style='\(look)'"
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
            mapPicture(video.index, filters + ["scale=out_color_matrix=bt601:out_range=tv"])
            output += ["-c:v", "libwebp_anim", "-quality", "75", "-compression_level", "4"]
        }
        output += ["-loop", "0"]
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
        var arguments: [String] = [], filters: [String] = []
        let isOpus = format == .webm || format == .opus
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
        // Opus names its surround layouts differently from most films.
        else if isOpus, (track?.channels ?? 2) > 2, !isJoined { filters.append("aformat=channel_layouts=5.1|7.1|stereo") }
        if !filters.isEmpty { arguments += ["-filter\(codec)", filters.joined(separator: ",")] }
        // The only rate of a CD's or a film's that Opus takes.
        let rate = isOpus ? 48_000 : settings.audio.sampleRate ?? track.map { min($0.sampleRate, limit) }
        // `loudnorm` may hand on 192 kHz.
        if let rate = rate ?? (isLevelled ? 48_000 : nil), rate != track?.sampleRate || isLevelled { arguments += ["-ar\(codec)", String(min(rate, limit))] }
        return arguments
    }

    private mutating func addAudioFile() throws {
        let track: AudioStream?
        switch options.audio {
        case .track(let index): track = info.audio.first { $0.index == index }
        default: track = info.audio.first
        }
        guard let track else { throw ConversionFailure.noAudio }
        if isJoined {
            join(size: nil, frameRate: 0, toSDR: false, withSound: true)
            output += ["-map", mapJoinedSound()]
        } else {
            output += ["-map", "0:\(track.index)"]
        }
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
            output += ["-map", "0:\(stream.index)", "-c:s:\(position)", codec] + retimedSubtitle(position)
            position += 1
        }
        guard let added = options.subtitles, case .track = added.mode else { return }
        addInput(added.file, start: options.cut?.start, duration: options.cut?.duration)
        let source = ["ass", "ssa"].contains(added.file.pathExtension.lowercased()) ? "ass" : added.file.pathExtension.lowercased() == "vtt" ? "webvtt" : "subrip"
        output += ["-map", "\(inputCount - 1):0", "-c:s:\(position)", subtitleCodec(from: source, isText: true) ?? "copy"] + retimedSubtitle(position)
        if let language = added.language { output += ["-metadata:s:s:\(position)", "language=\(language)"] }
        output += ["-disposition:s:\(position)", "default"]
    }

    /// No filter reaches a subtitle track: its times are changed on the way into the file.
    private func retimedSubtitle(_ position: Int) -> [String] {
        speed == 1 ? [] : ["-bsf:s:\(position)", "setts=ts=TS/\(CommandPlanner.seconds(speed)):duration=DURATION/\(CommandPlanner.seconds(speed))"]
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
