import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FormatChefCore

/// Speed, loudness, cropping and joining: what the commands say.
struct EditPlanTests {
    let source = URL(fileURLWithPath: "/films/a.mkv")

    func plan(_ info: MediaInfo, _ options: FileOptions = FileOptions(), _ id: String = "plays-everywhere", loudness: [SoundSource: Loudness] = [:], change: (inout ConversionSettings) -> Void = { _ in }) throws -> CommandPlan {
        var settings = try #require(Preset.builtIn(id)).settings
        change(&settings)
        return try CommandPlanner.plan(source: source, info: info, settings: settings, options: options, chip: .appleSilicon, loudness: loudness)
    }

    @Test func fasterDropsPicturesAndSlowerInventsNone() throws {
        let fast = try plan(.film()) { $0.speed = 2 }
        #expect(fast.encodesVideo && fast.duration == 30 && fast.frameRate == 30)
        #expect(fast.value("-vf") == "fps=15,setpts=PTS/2.000000,fps=30,format=yuv420p")
        #expect(fast.value("-filter:a:0") == "atempo=2.000000" && fast.value("-map_chapters") == "-1")
        let slow = try plan(.film()) { $0.speed = 0.25 }
        #expect(slow.duration == 240 && slow.frameRate == 7.5)
        #expect(slow.value("-vf") == "setpts=PTS/0.250000,fps=7.500000,format=yuv420p")
        #expect(slow.value("-filter:a:0") == "atempo=0.500000,atempo=0.500000")
        #expect(try plan(.film(), FileOptions(), "mp3") { $0.speed = 3 }.value("-filter:a") == "atempo=2.000000,atempo=1.500000")
    }

    @Test func whatIsCopiedKeepsItsSpeed() throws {
        for (options, id) in [(FileOptions(), "container-only"), (FileOptions(cut: TimeRangeCut(start: 0, end: 10, mode: .fast)), "plays-everywhere")] {
            let plan = try plan(.film(), options, id) { $0.speed = 2 }
            #expect(plan.copiesVideo && !plan.arguments.contains { $0.contains("atempo") || $0.contains("setpts") })
            #expect(plan.duration == options.cut?.duration ?? 60)
        }
    }

    @Test func aCropComesBeforeTheSizeAndCountsForIt() throws {
        let plan = try plan(.film(), FileOptions(crop: CropArea(x: 0.25, y: 0, width: 0.5, height: 1))) { $0.video.maxShortSide = 720 }
        #expect(plan.encodesVideo && plan.outputSize == PixelSize(720, 810))
        #expect(try #require(plan.value("-vf")).hasPrefix("crop=2*floor(iw*0.500000/2+0.01):2*floor(ih*1.000000/2+0.01):iw*0.250000:ih*0.000000,scale=720:810"))
    }

    @Test func soundIsBroughtToALoudnessOnceMeasured() throws {
        let lines = ["{", "\t\"input_i\" : \"-41.76\",", "\t\"input_tp\" : \"-38.02\",", "\t\"input_lra\" : \"14.20\",", "\t\"input_thresh\" : \"-51.76\",", "\t\"target_offset\" : \"0.05\"", "}"]
        let measured = try #require(Loudness(lines: lines))
        #expect(Loudness(lines: lines.map { $0.replacingOccurrences(of: "-41.76", with: "-inf") }) == nil)
        var settings = Preset.builtIn("plays-everywhere")!.settings
        settings.audio.loudness = -16
        let film = MediaInfo.film(audio: [AudioStream(codec: "aac", channels: 6)])
        settings.audio.channels = 2
        let sounds = CommandPlanner.soundsToMeasure(source: source, info: film, settings: settings, options: FileOptions())
        #expect(sounds == [SoundSource(file: source, stream: 1, cut: nil, channels: 2)])
        #expect(Loudness.measuring(sounds[0], for: -16).contains("aformat=channel_layouts=stereo,loudnorm=I=-16.0:TP=-1.5:LRA=11.0:print_format=json"))
        let plan = try CommandPlanner.plan(source: source, info: film, settings: settings, loudness: [sounds[0]: measured])
        // The picture still goes in as it is.
        #expect(plan.copiesVideo && plan.value("-c:a:0") == "aac_at" && plan.value("-ar:a:0") == "48000")
        #expect(plan.value("-filter:a:0") == "aformat=channel_layouts=stereo,loudnorm=I=-16.0:TP=-1.5:LRA=15.0:linear=true:measured_I=-41.76:measured_TP=-38.02:measured_LRA=14.2:measured_thresh=-51.76:offset=0.05")
        #expect(CommandPlanner.soundsToMeasure(source: source, info: film, settings: settings, options: FileOptions(audio: .none)) == [])
    }

    @Test func settingsAndOptionsOfTheFirstVersionStillRead() throws {
        // Written by 1.0.0, which knew neither speed nor loudness.
        let old = #"{"version":1,"presets":[{"id":"x","name":"A","settings":{"format":"mp4","video":{"codec":"h264","rate":{"quality":{"_0":"high"}},"rotation":0,"keepsMatchingVideo":false,"keepsHDR":true},"audio":{"bitRate":160},"animation":{"maxLongSide":480,"frameRate":12},"image":{"resize":{"original":{}},"quality":80,"keepsMetadata":true}}}]}"#
        let preset = try #require(try PresetFile.decoded(from: Data(old.utf8)).presets.first)
        #expect(preset.settings.speed == nil && preset.settings.audio.loudness == nil && preset.settings.video.rate == .quality(.high))
    }
}

/// The same with real files.
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct EditTests {
    let folder: Folder
    init() throws { folder = try Folder() }

    func convert(_ source: URL, _ settings: ConversionSettings, _ options: FileOptions = FileOptions()) async throws -> (file: URL, info: MediaInfo, log: Converter.Log) {
        let own = try await tools.inspect(source)
        let info = options.joined.isEmpty ? own : MediaInfo.joined(options.joined)
        let converter = Converter(ConversionRequest(source: source, info: info, settings: settings, options: options), tools: tools, temporaryFiles: folder.temporaryFiles)
        let result = try await converter.run()
        return (result.file, try await tools.inspect(result.file), converter.currentLog)
    }

    /// Start and length of every subtitle in the file.
    func subtitleTimes(_ file: URL) async throws -> [(Double, Double)] {
        let lines = Lines()
        _ = try await ToolProcess(tools.ffprobe, arguments: ["-v", "error", "-select_streams", "s:0", "-show_entries", "packet=pts_time,duration_time,size", "-of", "csv=p=0", file.path]) { lines.append($0) }.run()
        // Empty ones fill the gaps in MP4.
        return lines.all.map { $0.split(separator: ",").compactMap { Double($0) } }.filter { $0.count == 3 && $0[2] > 2 }.map { ($0[0], $0[1]) }
    }

    func loudness(_ file: URL) async throws -> Double {
        let exit = try await ToolProcess(tools.ffmpeg, arguments: Loudness.measuring(SoundSource(file: file), for: -16)).run()
        return try #require(Loudness(lines: exit.errorLines)).integrated
    }

    func color(_ file: URL, _ info: MediaInfo, at time: Double, x: Double, y: Double) async throws -> [Int] {
        let image = try #require(await tools.frames(of: file, info: info, at: [time], height: 180).first).image
        return try color(image, x: x, y: y)
    }

    func color(_ image: CGImage, x: Double, y: Double) throws -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height), width: Double(image.width), height: Double(image.height)))
        return pixel.prefix(3).map(Int.init)
    }

    /// One plain colour with a tone.
    func plain(_ name: String, _ color: String, size: String = "640x360", rate: Int = 30, seconds: Double = 2, sound: Bool = true, volume: String = "0dB") async throws -> URL {
        let file = folder.file(name)
        var arguments = ["-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "color=\(color):s=\(size):r=\(rate):d=\(seconds)"]
        if sound { arguments += ["-f", "lavfi", "-i", "sine=440:d=\(seconds):sample_rate=44100,volume=\(volume)", "-c:a", "aac_at", "-ac", "2"] }
        let exit = try await ToolProcess(tools.ffmpeg, arguments: arguments + ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-pix_fmt", "yuv420p", file.path]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
        return file
    }

    func part(_ file: URL, cut: TimeRangeCut? = nil) async throws -> JoinedPart { JoinedPart(source: file, info: try await tools.inspect(file), cut: cut) }

    static let everywhere = Preset.builtIn("plays-everywhere")!.settings

    @Test(arguments: [0.25, 0.5, 1.5, 4])
    func anotherSpeedTakesPictureSoundAndSubtitlesAlong(speed: Double) async throws {
        let clip = folder.file("clip.mkv"), text = folder.file("own.srt"), added = folder.file("added.srt")
        try "1\n00:00:01,000 --> 00:00:03,000\nOne\n\n2\n00:00:06,000 --> 00:00:07,000\nTwo\n".write(to: text, atomically: true, encoding: .utf8)
        try "1\n00:00:02,000 --> 00:00:04,000\nHai\n".write(to: added, atomically: true, encoding: .utf8)
        try await makeClip(clip, seconds: 8, input: ["-i", text.path, "-map", "0", "-map", "1", "-map", "2"], extra: ["-c:s", "srt"])
        var settings = Self.everywhere
        settings.speed = speed
        let whole = try await convert(clip, settings)
        #expect(abs((whole.info.duration ?? 0) - 8 / speed) < 0.15, "\(whole.info.duration ?? 0)")
        #expect(whole.info.audio.count == 1)
        let times = try await subtitleTimes(whole.file)
        #expect(times.count == 2 && abs(times[0].0 - 1 / speed) < 0.02 && abs(times[0].1 - 2 / speed) < 0.02 && abs(times[1].0 - 6 / speed) < 0.02, "\(times)")

        let cut = try await convert(clip, settings, FileOptions(cut: TimeRangeCut(start: 1, end: 7.5), subtitles: SubtitleChoice(file: added)))
        #expect(abs((cut.info.duration ?? 0) - 6.5 / speed) < 0.15, "\(cut.info.duration ?? 0)")
        #expect(cut.info.subtitles.count == 2)
        let own = try await subtitleTimes(cut.file)
        #expect(own.count == 2 && abs(own[1].0 - 5 / speed) < 0.02, "\(own)")

        let sound = try await convert(clip, { var settings = Preset.builtIn("m4a")!.settings; settings.speed = speed; return settings }())
        #expect(abs((sound.info.duration ?? 0) - 8 / speed) < 0.15)
    }

    @Test func subtitlesOnThePictureComeAtTheirMomentWhateverTheSpeed() async throws {
        let clip = try await plain("clip.mp4", "black", seconds: 8), text = folder.file("a.srt")
        try "1\n00:00:04,000 --> 00:00:06,000\n██████████████\n".write(to: text, atomically: true, encoding: .utf8)
        var settings = Self.everywhere
        settings.speed = 2
        let result = try await convert(clip, settings, FileOptions(cut: TimeRangeCut(start: 2, end: 8), subtitles: SubtitleChoice(file: text, mode: .burned(SubtitleStyle(fontSize: 60)))))
        // 4 to 6 s of the original are 1 to 2 s of the new file.
        for (time, isShown) in [(0.8, false), (1.2, true), (1.8, true), (2.3, false)] {
            #expect((try await color(result.file, result.info, at: time, x: 0.5, y: 0.85)[0] > 120) == isShown, "\(time)")
        }
    }

    @Test func aQuietFileComesUpToTheLoudnessAskedFor() async throws {
        let quiet = try await plain("quiet.mp4", "red", seconds: 6, volume: "-20dB")
        #expect(try await loudness(quiet) < -35)
        for target in [-14.0, -23] {
            for id in ["plays-everywhere", "container-only", "editing", "mp3", "opus"] {
                var settings = Preset.builtIn(id)!.settings
                settings.audio.loudness = target
                let result = try await convert(quiet, settings)
                #expect(abs(try await loudness(result.file) - target) < 1, "\(id) \(target)")
                #expect(result.info.audio.first.map { $0.sampleRate <= 48_000 } == true)
                if settings.format.family == .video, id != "editing" { #expect(result.log.commands.last?.contains("-c:v copy") == true) }
            }
        }
        // Silence stays silence, and doesn't stop the conversion.
        let silent = folder.file("silent.wav")
        try await makeTone(silent, extra: ["-af", "volume=0"])
        var settings = Preset.builtIn("mp3")!.settings
        settings.audio.loudness = -16
        #expect(try await convert(silent, settings).info.audio.count == 1)
    }

    @Test func aSampleRateLeftFromAnotherFormatDoesNotStopOpus() async throws {
        let song = try await plain("a.mp4", "red")
        for format in [OutputFormat.opus, .webm] {
            var settings = Preset.builtIn(format == .opus ? "mp3" : "plays-everywhere")!.settings
            settings.audio.sampleRate = 44_100
            settings.setFormat(format)
            #expect(try await convert(song, settings).info.audio.first?.sampleRate == 48_000)
        }
    }

    @Test func onlyThePartInsideTheCropStays() async throws {
        let clip = folder.file("halves.mp4")
        try await makeClip(clip, size: "1280x720", source: "color", input: ["-vf", "drawbox=x=640:w=640:h=720:color=red:t=fill"])
        let right = CropArea(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
        let video = try await convert(clip, Self.everywhere, FileOptions(crop: right))
        #expect(video.info.video?.size == PixelSize(640, 360))
        for x in [0.02, 0.98] { #expect(try await color(video.file, video.info, at: 1, x: x, y: 0.5)[0] > 180) }
        let gif = try await convert(clip, Preset.builtIn("gif")!.settings, FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 1)))
        #expect(gif.info.video?.size == PixelSize(427, 480))
        #expect(try await color(gif.file, gif.info, at: 1, x: 0.9, y: 0.5)[0] < 60)
        // Under a size, too, the cropped picture is what counts.
        let small = try await convert(clip, Preset.builtIn("under-10-mb")!.settings, FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 1)))
        #expect(small.info.video?.size == PixelSize(640, 720))
    }

    @Test func picturesAreCroppedAtFullSharpness() async throws {
        let file = folder.file("a.png"), out = folder.file("b.png")
        let context = try #require(CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        // Top left corner, in Core Graphics' upside down view of things.
        context.fill(CGRect(x: 0, y: 300, width: 500, height: 300))
        let writer = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(writer))
        let corner = CropArea(x: 0, y: 0, width: 0.5, height: 0.5)
        #expect(try ImageConverter.convert(file, to: out, format: .png, settings: ImageSettings(), crop: corner) == PixelSize(500, 300))
        let image = try #require(CGImageSourceCreateWithURL(out as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        for point in [0.01, 0.99] { let seen = try color(image, x: point, y: point); #expect(seen[0] > 250 && seen[1] < 5, "\(point) \(seen)") }
        #expect(try ImageConverter.convert(file, to: out, format: .jpeg, settings: ImageSettings(resize: .longSide(250)), crop: corner) == PixelSize(250, 150))
    }

    @Test func differentFilesBecomeOne() async throws {
        let red = try await part(try await plain("red.mp4", "red", volume: "-25dB"))
        let blue = try await part(try await plain("blue.mov", "blue", size: "360x640", rate: 25, seconds: 6), cut: TimeRangeCut(start: 1, end: 4))
        let green = try await part(try await plain("green.mkv", "lime", size: "1280x720", sound: false))
        let joined = FileOptions(joined: [red, blue, green])
        let info = MediaInfo.joined(joined.joined)
        #expect(info.duration.map { abs($0 - 7) < 0.1 } == true && info.video?.size == PixelSize(640, 360))
        var settings = Self.everywhere
        settings.audio.loudness = -20
        let film = try await convert(red.source, settings, joined)
        #expect(film.file.lastPathComponent == "red + 2.mp4")
        #expect(film.info.video?.size == PixelSize(640, 360) && film.info.audio.count == 1)
        #expect(abs((film.info.duration ?? 0) - 7) < 0.15, "\(film.info.duration ?? 0)")
        #expect(try await color(film.file, film.info, at: 1, x: 0.5, y: 0.5)[0] > 180)
        #expect(try await color(film.file, film.info, at: 3.5, x: 0.5, y: 0.5)[2] > 180)
        // Upright beside wide: black at the sides, not stretched.
        #expect(try await color(film.file, film.info, at: 3.5, x: 0.1, y: 0.5)[2] < 40)
        #expect(try await color(film.file, film.info, at: 6, x: 0.1, y: 0.5)[1] > 180)
        // Each as loud as the other.
        for cut in [TimeRangeCut(start: 0.2, end: 1.8), TimeRangeCut(start: 2.2, end: 4.8)] {
            let exit = try await ToolProcess(tools.ffmpeg, arguments: Loudness.measuring(SoundSource(file: film.file, cut: cut), for: -16)).run()
            #expect(abs(try #require(Loudness(lines: exit.errorLines)).integrated + 20) < 1.5)
        }

        settings.speed = 2
        #expect(abs((try await convert(red.source, settings, joined).info.duration ?? 0) - 3.5) < 0.15)
        for (id, seconds) in [("mp3", 7.0), ("gif", 7), ("under-10-mb", 7), ("editing", 7), ("web", 7)] {
            // The third has no sound: silence in a sound file.
            let result = try await convert(red.source, Preset.builtIn(id)!.settings, joined)
            #expect(abs((result.info.duration ?? 0) - seconds) < 0.2, "\(id) \(result.info.duration ?? 0)")
        }
        let mute = try await convert(red.source, Self.everywhere, FileOptions(audio: .none, joined: joined.joined))
        #expect(mute.info.audio.isEmpty)
    }

    @Test func hdrBesideOrdinaryColourBecomesOrdinary() async throws {
        let plainOne = try await part(try await plain("a.mp4", "gray"))
        let hdr = folder.file("hdr.mov")
        try await makeClip(hdr, video: ["-vf", "format=p010le,setparams=color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc", "-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-profile:v", "main10", "-tag:v", "hvc1"])
        let bright = try await part(hdr)
        try #require(bright.info.video?.isHDR == true)
        for (parts, isHDR) in [([plainOne, bright], false), ([bright, bright], true)] {
            let film = try await convert(parts[0].source, Preset.builtIn("smaller")!.settings, FileOptions(joined: parts))
            #expect(film.info.video?.isHDR == isHDR && abs((film.info.duration ?? 0) - 4) < 0.15)
        }
    }

    @Test func theEstimateCountsSpeedCropAndEveryPart() async throws {
        let first = folder.file("a.mov"), second = folder.file("b.mov")
        for file in [first, second] { try await makeClip(file, size: "1280x720", seconds: 10) }
        let parts = [try await part(first), try await part(second)]
        for (options, speed) in [(FileOptions(joined: parts), 1.0), (FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 0.5)), 1), (FileOptions(), 2), (FileOptions(), 0.5)] {
            var settings = Preset.builtIn("smaller")!.settings
            settings.speed = speed
            let info = options.joined.isEmpty ? parts[0].info : MediaInfo.joined(options.joined)
            let converter = Converter(ConversionRequest(source: first, info: info, settings: settings, options: options), tools: tools, temporaryFiles: folder.temporaryFiles)
            let estimate = try #require(await converter.estimatedBytes()), bytes = try await converter.run().bytes
            #expect(abs(Double(estimate) / Double(bytes) - 1) < 0.35, "\(speed) \(options.joined.count): \(estimate) for \(bytes)")
        }
    }
}
