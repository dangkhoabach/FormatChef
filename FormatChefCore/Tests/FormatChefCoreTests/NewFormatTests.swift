import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FormatChefCore

func run(_ arguments: String, _ file: URL) async throws {
    let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y"] + arguments.split(separator: " ").map(String.init) + [file.path]).run()
    try #require(exit.succeeded, "\(exit.errorLines.joined(separator: "\n"))")
}

/// One conversion from reading the file to reading the new one.
@discardableResult
func convert(_ source: URL, _ settings: ConversionSettings, _ options: FileOptions = FileOptions(), folder: Folder, info: MediaInfo? = nil) async throws -> (result: ConversionResult, info: MediaInfo, log: Converter.Log) {
    var known = info
    if known == nil { known = try await tools.inspect(source) }
    let converter = Converter(ConversionRequest(source: source, info: known!, settings: settings, options: options), tools: tools, temporaryFiles: folder.temporaryFiles)
    let result = try await converter.run()
    return (result, try await tools.inspect(result.file), converter.currentLog)
}

/// The colour at that place, from the top left corner, as shares of the picture.
func color(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height), width: Double(image.width), height: Double(image.height)))
    return pixel.map(Int.init)
}

func picture(_ file: URL, _ index: Int = 0) throws -> CGImage {
    try #require(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, index, nil) })
}

@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct NewSoundTests {
    /// Mono of a telephone, surround, and 24 bits: each has to come out as something the format holds.
    @Test(arguments: [OutputFormat.ogg, .ac3, .wavpack, .m4r, .m4a, .mp3], ["-ac 1 -ar 8000", "-ac 6 -ar 48000", "-ac 2 -ar 96000 -c:a pcm_s24le", "-ac 2 -ar 22050"])
    func everySoundFits(format: OutputFormat, kind: String) async throws {
        let folder = try Folder(), source = folder.file("sound.wav")
        try await run("-f lavfi -i sine=440:d=3 \(kind)", source)
        let channels = try #require(try await tools.inspect(source).audio.first).channels
        for rate in [64, 192, 320] {
            let (_, info, _) = try await convert(source, ConversionSettings(format: format, audio: AudioSettings(bitRate: rate)), folder: folder)
            let track = try #require(info.audio.first)
            let most = switch format { case .mp3, .m4r: 2; default: 6 }
            #expect(track.codec == format.audioCodec && track.channels == min(channels, most) && abs((info.duration ?? 0) - 3) < 0.1)
            if format == .wavpack { #expect(try await track.sampleRate == tools.inspect(source).audio[0].sampleRate) }
        }
    }

    @Test func aRingtoneEndsWhereIPhonesDo() async throws {
        let folder = try Folder(), source = folder.file("song.wav")
        try await makeTone(source, seconds: 55)
        let settings = Preset.builtIn("ringtone")!.settings, whole = try await tools.inspect(source)
        let (result, info, _) = try await convert(source, settings, folder: folder)
        #expect(result.file.pathExtension == "m4r" && abs((info.duration ?? 0) - 40) < 0.1 && result.breaksOffAt == nil)
        #expect(CommandPlanner.leftOut(whole, settings: settings, options: FileOptions()) == [.ringtone(after: 40)])
        let part = FileOptions(cut: TimeRangeCut(start: 10, end: 30))
        #expect(CommandPlanner.leftOut(whole, settings: settings, options: part).isEmpty)
        #expect(abs((try await convert(source, settings, part, folder: folder).info.duration ?? 0) - 20) < 0.1)
        #expect(try await AVURLAsset(url: result.file).load(.isPlayable))
    }

    /// How loud the subwoofer's channel is at its loudest, in decibels; nil when there is none.
    func subwoofer(_ file: URL) async throws -> Double? {
        let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-hide_banner", "-nostats", "-i", file.path, "-map", "0:a:0", "-af", "pan=mono|c0=LFE,volumedetect", "-f", "null", "-"]).run()
        return exit.errorLines.compactMap { line in line.range(of: "max_volume: ").flatMap { Double(line[$0.upperBound...].dropLast(3)) } }.first
    }

    /// A tone for the subwoofer alone. AAC and Apple Lossless have no place for some of the ways speakers stand, and whatever they make of those, it has to be in it.
    @Test(arguments: ["7.1", "5.1(side)", "6.1", "3.1", "2.1"])
    func theSubwooferIsNeverLeftOut(layout: String) async throws {
        let folder = try Folder(), source = folder.file("deep.wav"), film = folder.file("film.mkv")
        try await run("-f lavfi -i sine=60:d=2 -af pan=\(layout)|LFE=c0", source)
        try await run("-f lavfi -i testsrc2=s=320x180:r=25:d=2 -i \(source.path) -c:v h264_videotoolbox -b:v 1M -c:a flac", film)
        #expect(try await tools.inspect(source).audio.first?.layout == layout)
        let loud = try #require(try await subwoofer(source))
        for (file, settings) in [(source, ConversionSettings(format: .m4a)), (source, ConversionSettings(format: .alac)), (film, Preset.builtIn("plays-everywhere")!.settings)] {
            let (result, info, _) = try await convert(file, settings, folder: folder)
            let heard = try #require(try await subwoofer(result.file), "\(settings.format) \(info.audio.first?.layout ?? "")")
            // Mixing makes everything a little quieter, so that nothing gets too loud.
            #expect(heard > loud - 9, "\(settings.format) \(info.audio.first?.layout ?? ""): \(heard) dB")
            #expect(try await AVURLAsset(url: result.file).load(.isPlayable))
        }
        // Two of them after each other are one sound at the usual layout of so many speakers.
        guard layout == "7.1" else { return }
        let part = JoinedPart(source: source, info: try await tools.inspect(source))
        let joined = try await convert(source, ConversionSettings(format: .m4a), FileOptions(joined: [part, part]), folder: folder)
        #expect(try #require(try await subwoofer(joined.result.file)) > loud - 9 && abs((joined.info.duration ?? 0) - 4) < 0.2)
    }

    /// Encoding a track again that already is what is asked for only makes it worse.
    @Test func soundThatFitsIsTakenAsItIs() async throws {
        let folder = try Folder(), film = folder.file("film.mp4"), song = folder.file("song.mp3")
        try await makeClip(film)
        try await run("-f lavfi -i sine=440:d=3 -ac 2 -b:a 320k -metadata title=Sea -metadata artist=Us", song)
        func packets(_ file: URL) async throws -> Int { try await tools.packetSizes(ofSound: file).reduce(0, +) }

        let (taken, _, log) = try await convert(film, Preset.builtIn("m4a")!.settings, folder: folder)
        #expect(log.commands[0].contains("-c:a copy"))
        #expect(try await packets(taken.file) == packets(film))
        // More than asked for is encoded, unless somebody wants it as it is.
        #expect(try await !convert(song, Preset.builtIn("mp3")!.settings, folder: folder).log.commands[0].contains("copy"))
        var settings = Preset.builtIn("mp3")!.settings
        settings.audio.keepsSound = true
        let (same, _, _) = try await convert(song, settings, folder: folder)
        #expect(try await packets(same.file) == packets(song))
        #expect(try await tags(same.file)["title"] == "Sea")
        // What changes the sound has to encode it all the same.
        for change: (inout ConversionSettings) -> Void in [{ $0.speed = 2 }, { $0.audio.loudness = -14 }, { $0.ffmpegArguments = "-af volume=2" }, { $0.setFormat(.ogg) }] {
            var changed = settings
            change(&changed)
            #expect(!CommandPlanner.keepsSound(try await tools.inspect(song), settings: changed, options: FileOptions()))
        }
        settings = Preset.builtIn("m4a")!.settings
        settings.audio.keepsSound = false
        #expect(!CommandPlanner.keepsSound(try await tools.inspect(film), settings: settings, options: FileOptions()))
    }

    func tags(_ file: URL) async throws -> [String: String] {
        struct Output: Decodable { struct Format: Decodable { var tags: [String: String]? }; var format: Format }
        let lines = Lines()
        _ = try await ToolProcess(tools.ffprobe, arguments: ["-v", "error", "-show_format", "-of", "json", file.path]) { lines.append($0) }.run()
        return try JSONDecoder().decode(Output.self, from: Data(lines.all.joined().utf8)).format.tags ?? [:]
    }

    /// The cover goes in, gets replaced or is taken out, and neither the names nor the sound change.
    @Test(arguments: [OutputFormat.mp3, .m4a, .alac, .flac, .aiff])
    func coversComeAndGo(format: OutputFormat) async throws {
        let folder = try Folder(), song = folder.file("song.\(format.fileExtension)"), cover = folder.file("cover.png")
        try folder.write(Drawn.data(Drawn.image(PixelSize(1800, 1800)) { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 1800, height: 1800)) }, "public.png"), "cover.png")
        try await run("-f lavfi -i sine=440:d=3 -ac 2 -metadata title=Sea -metadata artist=Us \(format == .alac ? "-c:a alac" : format == .aiff ? "-write_id3v2 1" : "")", song)
        #expect(try await tools.inspect(song).coverIndex == nil)
        var settings = ConversionSettings(format: format)
        settings.audio.keepsSound = true

        let (with, info, log) = try await convert(song, settings, FileOptions(cover: .replace(cover)), folder: folder)
        #expect(info.kind == .audio && info.coverSize == PixelSize(1400, 1400) && log.commands[0].contains("-c:a copy"))
        #expect(try await tags(with.file)["title"] == "Sea")
        #expect(try await tools.packetSizes(ofSound: with.file) == tools.packetSizes(ofSound: song))
        #expect(await tools.cover(of: with.file, info: info)?.width == 600)
        // macOS finds it too.
        if format != .flac { #expect(try await AVURLAsset(url: with.file).load(.metadata).contains { $0.commonKey == .commonKeyArtwork }) }
        // It stays by itself, also in a part of the song, and goes when it isn't wanted.
        #expect(try await convert(with.file, settings, folder: folder).info.coverIndex != nil)
        let part = try await convert(with.file, settings, FileOptions(cut: TimeRangeCut(start: 1, end: 2)), folder: folder).info
        #expect(part.coverSize == PixelSize(1400, 1400) && abs((part.duration ?? 0) - 1) < 0.15)
        #expect(try await convert(with.file, settings, FileOptions(cover: CoverChoice.none), folder: folder).info.coverIndex == nil)
        #expect(CommandPlanner.leftOut(info, settings: ConversionSettings(format: .ogg), options: FileOptions()) == [.cover])
        // Gone meanwhile.
        try FileManager.default.removeItem(at: cover)
        await #expect(throws: ConversionFailure.picture(name: "cover.png")) { try await convert(song, settings, FileOptions(cover: .replace(cover)), folder: folder) }
    }
}

@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct NewFilmTests {
    static let arrow = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 12'><rect width='12' height='12' fill='#ff0000'/></svg>"

    /// Left half see-through, right half red, from ffmpeg into every kind that keeps it, and back.
    @Test func whatIsSeeThroughStaysSoInWebM() async throws {
        let folder = try Folder(), source = folder.file("source.mov")
        try await run("-f lavfi -i color=red:s=320x180:r=25:d=1,format=rgba,geq=r=255:g=0:b=0:a='if(gt(X,160),255,0)' -c:v prores_ks -profile:v 4 -pix_fmt yuva444p10le", source)
        let (web, info, _) = try await convert(source, Preset.builtIn("transparent-web")!.settings, folder: folder)
        #expect(info.video?.codec == "vp9" && info.video?.hasAlpha == true)
        let (back, second, _) = try await convert(web.file, Preset.builtIn("transparent")!.settings, folder: folder)
        #expect(second.video?.hasAlpha == true)
        for (file, known) in [(web.file, info), (back.file, second)] {
            let settings = ConversionSettings(format: .png, frames: FrameSettings(mode: .moment(0.5)))
            let frames = try await Converter(ConversionRequest(source: file, info: known, settings: settings), tools: tools, temporaryFiles: folder.temporaryFiles).run()
            let image = try picture(frames.file)
            #expect(color(image, 0.2, 0.5)[3] < 8 && color(image, 0.8, 0.5)[3] > 247 && color(image, 0.8, 0.5)[0] > 240, "\(file.lastPathComponent)")
        }
        // Without it the same film is an ordinary one.
        #expect(try await convert(source, Preset.builtIn("web")!.settings, folder: folder).info.video?.hasAlpha == false)
    }

    /// Frame rates that MPEG-4 can't count as they are, and sound it has no more than two channels for.
    @Test(arguments: ["30000/1001", "24000/1001", "25", "12.34", "120000/1001"])
    func anAVITakesEveryFrameRate(rate: String) async throws {
        let folder = try Folder(), source = folder.file("film.mkv")
        try await run("-f lavfi -i testsrc2=s=640x360:r=\(rate):d=2 -f lavfi -i sine=440:d=2 -c:v h264_videotoolbox -b:v 2M -c:a aac_at -ac 6", source)
        for speed in [nil, 1.5] {
            var settings = ConversionSettings(format: .avi, video: VideoSettings(codec: .mpeg4))
            settings.speed = speed
            let (_, info, _) = try await convert(source, settings, folder: folder)
            #expect(info.video?.codec == "mpeg4" && info.audio.first?.channels == 2 && abs((info.duration ?? 0) - 2 / (speed ?? 1)) < 0.15, "\(info.duration ?? 0)")
        }
    }

    @Test func filmsGetUnderASizeInTheOldKindsToo() async throws {
        let folder = try Folder(), source = folder.file("film.mp4")
        try await makeClip(source, size: "1280x720", seconds: 6)
        for format in [OutputFormat.avi, .ts] {
            let settings = ConversionSettings(format: format, video: VideoSettings(codec: format.videoCodecs[0], rate: .targetSize(700_000)))
            #expect(try await convert(source, settings, folder: folder).result.bytes <= 700_000)
        }
    }

    // MARK: - One picture and sound

    @Test(arguments: ["plays-everywhere", "smaller", "web", "editing"])
    func aPictureAndASongBecomeAFilm(id: String) async throws {
        let folder = try Folder(), song = folder.file("song.mp3"), cover = folder.file("Cover.svg")
        try await run("-f lavfi -i sine=440:d=12 -ac 2 -b:a 128k -metadata title=Sea", song)
        try folder.write(Data(Self.arrow.utf8), "Cover.svg")
        let picked = try await tools.inspect(cover), still = StillPicture(file: cover, size: try #require(picked.imageSize))
        #expect(still.size == PixelSize(1024, 512))
        let known = MediaInfo.still(still, try await tools.inspect(song))
        let (result, info, _) = try await convert(song, Preset.builtIn(id)!.settings, FileOptions(still: still), folder: folder, info: known)
        #expect(result.file.deletingPathExtension().lastPathComponent == "song" && info.video?.size == PixelSize(1024, 512) && info.video?.frameRate == 25)
        #expect(abs((info.duration ?? 0) - 12) < 0.15 && info.audio.count == 1)
        let images = await tools.frames(of: result.file, info: info, at: [0.5, 6, 11.5], height: 200).map(\.image)
        #expect(images.count == 3)
        for image in images {
            #expect(color(image, 0.2, 0.5)[0] > 245 && color(image, 0.2, 0.5)[1] < 12 && color(image, 0.8, 0.5)[0] < 12, "\(color(image, 0.2, 0.5)) \(color(image, 0.8, 0.5))")
        }
    }

    @Test func aSongIsShownWithItsOwnCover() async throws {
        let folder = try Folder(), song = folder.file("song.mp3"), plain = folder.file("plain.mp3")
        try folder.write(Drawn.data(Drawn.image(PixelSize(601, 601)) { $0.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 601, height: 601)) }), "blue.jpg")
        try await run("-f lavfi -i sine=440:d=8 -ac 2", plain)
        try await run("-i \(plain.path) -i \(folder.file("blue.jpg").path) -map 0 -map 1 -c copy -disposition:v attached_pic", song)
        let sound = try await tools.inspect(song), still = StillPicture(file: nil, size: try #require(sound.coverSize))
        let options = FileOptions(cut: TimeRangeCut(start: 2, end: 7), still: still)
        let (_, info, _) = try await convert(song, Preset.builtIn("plays-everywhere")!.settings, options, folder: folder, info: .still(still, sound))
        #expect(info.video?.size == PixelSize(600, 600) && abs((info.duration ?? 0) - 5) < 0.15 && info.coverIndex == nil)
    }

    /// Phones record what is held upright lying on its side, and say that it is to be turned. TS and AVI can't say that: there it is encoded upright.
    @Test func aFilmThatIsShownTurnedStaysUpright() async throws {
        let folder = try Folder(), lying = folder.file("lying.mp4"), film = folder.file("phone.mp4")
        try await makeClip(lying, seconds: 1)
        try await run("-display_rotation 90 -i \(lying.path) -c copy", film)
        let known = try await tools.inspect(film)
        #expect(known.video?.rotation != 0 && known.video?.size == PixelSize(360, 640))
        for format in [OutputFormat.mp4, .mov, .mkv, .ts] {
            var settings = Preset.builtIn("plays-everywhere")!.settings
            settings.setFormat(format)
            let (_, info, log) = try await convert(film, settings, folder: folder, info: known)
            #expect(info.video?.size == PixelSize(360, 640), "\(format)")
            #expect(log.commands[0].contains("-c:v copy") == (format != .ts), "\(format)")
            #expect(CommandPlanner.leftOut(known, settings: settings, options: FileOptions()).isEmpty)
            // Asked to leave the picture as it is, it says what comes of that.
            settings.video.codec = .copy
            #expect(CommandPlanner.leftOut(known, settings: settings, options: FileOptions()) == (format == .ts ? [.turn] : []), "\(format)")
        }
    }

    /// ffmpeg can't search a moving WebP: asked to start anywhere, even at the beginning, it reads nothing.
    @Test func aMovingWebPGivesAPictureAndAPart() async throws {
        let folder = try Folder(), source = folder.file("moving.webp")
        try await run("-f lavfi -i testsrc2=s=320x240:r=10:d=2 -loop 0", source)
        let known = try await tools.inspect(source)
        for second in [0, 1.5] {
            let still = try await convert(source, ConversionSettings(format: .png, frames: FrameSettings(mode: .moment(second))), folder: folder, info: known).result
            #expect(still.file.pathExtension == "png" && ImageConverter.inspect(still.file)?.imageSize == PixelSize(320, 240))
        }
        #expect(await tools.frames(of: source, info: known, at: [0, 1.2], height: 120).count == 2)
        let part = FileOptions(cut: TimeRangeCut(start: 0.5, end: 1.5))
        for id in ["gif", "plays-everywhere"] {
            let info = try await convert(source, Preset.builtIn(id)!.settings, part, folder: folder, info: known).info
            #expect(abs((info.duration ?? 0) - 1) < 0.15, "\(id): \(info.duration ?? 0)")
        }
    }

    // MARK: - Subtitles

    static let lines = "1\n00:00:01,000 --> 00:00:02,000\nXin chào\n\n2\n00:00:03,000 --> 00:00:04,500\n<i>Tạm biệt</i>\n"

    @Test func subtitlesGoIntoAFileOfTheirOwn() async throws {
        let folder = try Folder(), film = folder.file("film.mkv"), other = Self.lines.replacingOccurrences(of: "Xin chào", with: "Hello")
        try folder.write(Data(Self.lines.utf8), "vi.srt")
        try folder.write(Data(other.utf8), "en.srt")
        try await run("-f lavfi -i testsrc2=s=320x180:r=25:d=6 -i \(folder.file("vi.srt").path) -i \(folder.file("en.srt").path) -map 0 -map 1 -map 2 -c:v h264_videotoolbox -b:v 1M -c:s:0 srt -c:s:1 ass -metadata:s:s:0 language=vie -metadata:s:s:1 language=eng", film)
        let known = try await tools.inspect(film)
        #expect(known.subtitles.map(\.language) == ["vie", "eng"])
        for (id, start) in [("srt", "1\n00:00:01,000"), ("vtt", "WEBVTT"), ("ass", "[Script Info]")] {
            let (result, info, _) = try await convert(film, Preset.builtIn(id)!.settings, folder: folder)
            let text = try String(contentsOf: result.file, encoding: .utf8)
            #expect(text.hasPrefix(start) && text.contains("Xin chào") && !text.contains("Hello") && info.kind == .subtitles && result.size == nil)
        }
        let second = try await convert(film, Preset.builtIn("srt")!.settings, FileOptions(subtitleTrack: known.subtitles[1].index), folder: folder).result.file
        #expect(try String(contentsOf: second, encoding: .utf8).contains("Hello"))
        // A part of the film counts from its own start.
        let part = try await convert(film, Preset.builtIn("srt")!.settings, FileOptions(cut: TimeRangeCut(start: 2.5, end: 6)), folder: folder).result.file
        #expect(try String(contentsOf: part, encoding: .utf8).contains("00:00:00,500 --> 00:00:02,000"))
        #expect(!Preset.builtIn("srt")!.settings.accepts(.film(subtitles: [SubtitleStream(codec: "hdmv_pgs_subtitle")])))
    }

    /// Files from before Unicode come out in UTF-8, as files of their own and as a track of a film.
    @Test func oldSubtitleFilesBecomeNewOnes() async throws {
        let folder = try Folder(), old = folder.file("old.srt"), film = folder.file("film.mp4")
        try folder.write(try #require(Self.lines.data(using: .utf16)), "old.srt")
        try await makeClip(film, seconds: 5)
        let (result, info, _) = try await convert(old, Preset.builtIn("vtt")!.settings, folder: folder)
        #expect(try info.subtitles.count == 1 && String(contentsOf: result.file, encoding: .utf8).contains("Xin chào"))
        let options = FileOptions(subtitles: SubtitleChoice(file: old, language: "vie"))
        let with = try await convert(film, Preset.builtIn("plays-everywhere")!.settings, options, folder: folder).result.file
        let back = try await convert(with, Preset.builtIn("srt")!.settings, folder: folder).result.file
        #expect(try String(contentsOf: back, encoding: .utf8).contains("Tạm biệt"))
    }

    @Test func theNewFileMayKeepTheDaysOfTheOriginal() async throws {
        let folder = try Folder(), source = folder.file("film.mp4"), day = Date(timeIntervalSince1970: 1_500_000_000)
        try await makeClip(source, seconds: 1)
        try FileManager.default.setAttributes([.creationDate: day, .modificationDate: day.addingTimeInterval(60)], ofItemAtPath: source.path)
        for keeps in [true, false] {
            var request = ConversionRequest(source: source, info: try await tools.inspect(source), settings: Preset.builtIn("mp3")!.settings)
            request.keepsDates = keeps
            let file = try await Converter(request, tools: tools, temporaryFiles: folder.temporaryFiles).run().file
            let values = try file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            #expect((values.creationDate == day && values.contentModificationDate == day.addingTimeInterval(60)) == keeps)
        }
    }
}

@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct NewPictureTests {
    func photo(_ folder: Folder, _ name: String = "photo.jpg", _ size: PixelSize = PixelSize(1600, 1200)) throws -> URL {
        try folder.write(Drawn.data(Drawn.photo(7, size), name.hasSuffix("png") ? "public.png" : "public.jpeg"), name)
        return folder.file(name)
    }

    @Test(arguments: [OutputFormat.jp2, .psd, .bmp, .pdf, .ico, .icns])
    func everyNewKindCanBeReadBack(format: OutputFormat) async throws {
        let folder = try Folder(), source = try photo(folder)
        let settings = ConversionSettings(format: format)
        let result = try await Converter(ConversionRequest(source: source, info: try await tools.inspect(source), settings: settings), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        #expect(result.file.lastPathComponent == "photo.\(format.rawValue)" && result.bytes > 0)
        guard format != .pdf else {
            let page = try #require(CGPDFDocument(result.file as CFURL)?.page(at: 1)).getBoxRect(.mediaBox)
            // No size of its own: as long as A4.
            #expect(abs(page.width - 842) < 1 && abs(page.height - 631.5) < 1)
            return
        }
        #expect(result.size == [.ico: PixelSize(256, 256), .icns: PixelSize(1024, 1024)][format] ?? PixelSize(1600, 1200))
        let old = try picture(source), new = try picture(result.file)
        if !format.isIcon { for (x, y) in [(0.3, 0.3), (0.7, 0.6)] { #expect(zip(color(old, x, y), color(new, x, y)).allSatisfy { abs($0 - $1) < 40 }) } }
    }

    /// macOS draws a HEIC with a see-through layer that the file doesn't have: the new file would carry one for nothing, a third larger as a TIFF.
    @Test(arguments: [OutputFormat.png, .tiff, .psd, .jp2])
    func aSolidPhotoGetsNoSeeThroughLayer(format: OutputFormat) async throws {
        let folder = try Folder(), size = PixelSize(800, 600)
        try folder.write(Drawn.data(Drawn.photo(3, size), "public.heic"), "solid.heic")
        let holed = Drawn.image(size, isTransparent: true) { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 400, height: 600)) }
        try folder.write(Drawn.data(holed, "public.heic"), "holed.heic")
        for settings in [ImageSettings(), ImageSettings(resize: .longSide(400))] {
            for crop in [nil, CropArea(x: 0, y: 0, width: 0.75, height: 1)] {
                let solid = try picture(try await convert(folder.file("solid.heic"), ConversionSettings(format: format, image: settings), FileOptions(crop: crop), folder: folder).result.file)
                #expect(!ImageConverter.hasAlpha(solid), "\(settings.resize) \(crop == nil)")
                #expect(zip(color(solid, 0.3, 0.3), color(Drawn.photo(3, size), crop == nil ? 0.3 : 0.225, 0.3)).allSatisfy { abs($0 - $1) < 40 })
                // What is see-through stays so.
                let kept = try picture(try await convert(folder.file("holed.heic"), ConversionSettings(format: format, image: settings), FileOptions(crop: crop), folder: folder).result.file)
                #expect(color(kept, 0.9, 0.5)[3] == 0 && color(kept, 0.1, 0.5)[3] == 255 && color(kept, 0.1, 0.5)[0] > 240, "\(settings.resize) \(crop == nil): \(color(kept, 0.1, 0.5))")
            }
        }
    }

    @Test func iconsHoldEverySizeUpToThePicture() async throws {
        let folder = try Folder(), source = try photo(folder, "small.png", PixelSize(100, 60))
        func sides(_ file: URL) throws -> [Int] {
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            return (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil)?.width }.sorted()
        }
        let ico = try await convert(source, Preset.builtIn("ico")!.settings, folder: folder).result
        #expect(try sides(ico.file) == [16, 24, 32, 48, 64])
        // In the middle, with nothing above and below.
        let largest = try picture(ico.file)
        #expect(largest.width == 64 && color(largest, 0.5, 0.05)[3] == 0 && color(largest, 0.5, 0.5)[3] == 255)
        let icns = try await convert(try photo(folder, "large.png", PixelSize(2000, 2000)), Preset.builtIn("icns")!.settings, folder: folder).result
        #expect(Set(try sides(icns.file)).isSuperset(of: [16, 32, 128, 256, 512, 1024]))
        // Apple's own program takes it apart.
        let exit = try await ToolProcess(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "iconset", "-o", folder.file("new.iconset").path, icns.file.path]).run()
        #expect(try exit.succeeded && FileManager.default.contentsOfDirectory(atPath: folder.file("new.iconset").path).count == 10)
    }

    /// A JPEG goes into a PDF as it is, but not what it says about where it was taken.
    @Test func aPDFHoldsTheJPEGWithoutItsPlace() async throws {
        let folder = try Folder(), plain = Drawn.photo(3, PixelSize(1200, 900)), data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        let place: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 21.03, kCGImagePropertyGPSLatitudeRef: "N"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Secretcam"], kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300]
        CGImageDestinationAddImage(destination, plain, place as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        try folder.write(data as Data, "photo.jpg")
        #expect((data as Data).range(of: Data("Secretcam".utf8)) != nil)
        let pdf = try await Converter(ConversionRequest(source: folder.file("photo.jpg"), info: try await tools.inspect(folder.file("photo.jpg")), settings: Preset.builtIn("pdf")!.settings), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        let written = try Data(contentsOf: pdf.file)
        #expect(written.range(of: Data("Secretcam".utf8)) == nil && abs(written.count - data.length) < 20_000)
        #expect(try #require(CGPDFDocument(pdf.file as CFURL)?.page(at: 1)).getBoxRect(.mediaBox).width == 288)
        let clean = try #require(PictureWriter.withoutDetails(data as Data))
        let image = try #require(CGImageSourceCreateWithData(clean as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let old = try picture(folder.file("photo.jpg"))
        #expect(color(image, 0.4, 0.4) == color(old, 0.4, 0.4) && image.width == 1200)
        #expect(PictureWriter.withoutDetails(Data([1, 2, 3])) == nil && PictureWriter.withoutDetails(clean.prefix(5000)) != nil)
    }

    @Test func aScanOfManyPagesBecomesAPDFOfAsMany() async throws {
        let folder = try Folder(), data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 3, nil))
        for number in 1...3 { CGImageDestinationAddImage(destination, Drawn.numbered(number, PixelSize(200, 300)), nil) }
        #expect(CGImageDestinationFinalize(destination))
        try folder.write(data as Data, "scan.tiff")
        let info = try await tools.inspect(folder.file("scan.tiff"))
        #expect(CommandPlanner.leftOut(info, settings: Preset.builtIn("pdf")!.settings, options: FileOptions()).isEmpty)
        let pdf = try await Converter(ConversionRequest(source: folder.file("scan.tiff"), info: info, settings: Preset.builtIn("pdf")!.settings), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        #expect(CGPDFDocument(pdf.file as CFURL)?.numberOfPages == 3)
    }

    // MARK: - Under a size

    @Test(arguments: [OutputFormat.jpeg, .webp, .heic, .avif, .jxl, .jp2, .png, .pdf], [Int64(60_000), 250_000])
    func picturesStayUnderTheirSize(format: OutputFormat, limit: Int64) async throws {
        let folder = try Folder(), source = try photo(folder, "photo.png")
        let settings = ConversionSettings(format: format, image: ImageSettings(maxBytes: limit))
        let result = try await Converter(ConversionRequest(source: source, info: try await tools.inspect(source), settings: settings), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        #expect(result.bytes <= limit, "\(result.bytes)")
        // Not far below it either, unless the whole picture at its best takes less.
        let isWhole = result.size == PixelSize(1600, 1200)
        #expect(result.bytes > limit * (isWhole ? 1 : 6) / (isWhole ? 20 : 10), "\(result.bytes) \(String(describing: result.size))")
        #expect(folder.names.count == 2)
    }

    @Test func aPictureThatIsSmallEnoughStaysAsItIs() async throws {
        let folder = try Folder(), source = try photo(folder, "photo.jpg", PixelSize(400, 300))
        let result = try await convert(source, Preset.builtIn("picture-under-1-mb")!.settings, folder: folder).result
        #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: result.file.path))
        await #expect(throws: ConversionFailure.pictureCannotReachSize(bytes: 50)) { try await convert(source, ConversionSettings(format: .jpeg, image: ImageSettings(maxBytes: 50)), folder: folder) }
    }

    // MARK: - Kinds macOS can't read

    @Test func drawingsAreDrawnAtTheSizeAskedFor() async throws {
        let folder = try Folder(), source = folder.file("arrow.svg")
        try folder.write(Data(NewFilmTests.arrow.utf8), "arrow.svg")
        let info = try await tools.inspect(source)
        #expect(info.kind == .image && info.isDrawing == true && info.imageSize == PixelSize(1024, 512))
        for (resize, size) in [(ImageResize.original, PixelSize(1024, 512)), (.longSide(3000), PixelSize(3000, 1500)), (.percent(50), PixelSize(512, 256))] {
            let result = try await convert(source, ConversionSettings(format: .png, image: ImageSettings(resize: resize)), folder: folder).result
            #expect(result.size == size)
            let image = try picture(result.file)
            #expect(color(image, 0.25, 0.5) == [255, 0, 0, 255] && color(image, 0.75, 0.5)[3] == 0)
            // Sharp: the edge is one pixel wide at most.
            #expect(color(image, 0.5 - 2 / Double(size.width), 0.5)[3] == 255 && color(image, 0.5 + 2 / Double(size.width), 0.5)[3] == 0)
        }
        let part = CropArea(x: 0, y: 0, width: 0.5, height: 1)
        let cut = try await convert(source, ConversionSettings(format: .png, image: ImageSettings(resize: .longSide(900))), FileOptions(crop: part), folder: folder).result
        #expect(cut.size == PixelSize(900, 900))
        #expect(try await convert(source, Preset.builtIn("jpeg")!.settings, folder: folder).info.formatName == "JPEG")
        #expect(try await convert(source, Preset.builtIn("icns")!.settings, folder: folder).result.size == PixelSize(1024, 1024))
        #expect(try await convert(source, ConversionSettings(format: .jpeg, image: ImageSettings(maxBytes: 9000)), folder: folder).result.bytes <= 9000)
    }

    /// One that only says its shape, and no size: WebKit gives it 37 by 150, which is not the shape it has.
    @Test(arguments: [("viewBox='0 0 100 400'", PixelSize(256, 1024)), ("viewBox='0 0 400 100'", PixelSize(1024, 256)), ("viewBox='0 0 3 7'", PixelSize(439, 1024)),
                      ("viewBox='0 0 100 400' width='100%' height='100%'", PixelSize(256, 1024)), ("viewBox='0 0 100 400' width='10' height='40'", PixelSize(256, 1024)),
                      ("viewBox='0 0 100 400' width='300' height='300' preserveAspectRatio='none'", PixelSize(1024, 1024)), ("width='30' height='70'", PixelSize(439, 1024))])
    func aDrawingKeepsItsShape(says: String, size: PixelSize) async throws {
        let folder = try Folder(), source = folder.file("tall.svg")
        try folder.write(Data("<svg xmlns='http://www.w3.org/2000/svg' \(says)><rect width='400' height='400' fill='#00f'/></svg>".utf8), "tall.svg")
        #expect(try await tools.inspect(source).imageSize == size)
        #expect(try await convert(source, Preset.builtIn("png")!.settings, folder: folder).result.size == size)
    }

    /// It shows what is in it, and nothing else: no script runs, and no other file is read.
    @Test func aDrawingReachesNothingElse() async throws {
        let folder = try Folder()
        try folder.write(Drawn.data(Drawn.image(PixelSize(64, 64)) { $0.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 64, height: 64)) }, "public.png"), "secret.png")
        let drawing = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100" height="100"><rect id="r" width="100" height="100" fill="red"/>
        <image href="\(folder.file("secret.png").absoluteString)" width="100" height="100"/><script>document.getElementById("r").setAttribute("fill", "blue")</script></svg>
        """
        try folder.write(Data(drawing.utf8), "a.svg")
        let file = try await convert(folder.file("a.svg"), Preset.builtIn("png")!.settings, folder: folder).result.file
        #expect(color(try picture(file), 0.5, 0.5) == [255, 0, 0, 255])
        for (name, text) in [("broken.svg", "<svg broken"), ("empty.svg", ""), ("other.svg", "GIF89a")] {
            try folder.write(Data(text.utf8), name)
            await #expect(throws: ConversionFailure.unreadable) { try await tools.inspect(folder.file(name)) }
        }
    }

    @Test(arguments: ["qoi", "pcx", "dpx", "xbm", "sun"])
    func kindsOnlyFFmpegReadsAreOrdinaryPictures(kind: String) async throws {
        let folder = try Folder(), source = folder.file("picture.\(kind)")
        try await run("-f lavfi -i color=red:s=320x200,format=rgb24 -frames:v 1", source)
        let info = try await tools.inspect(source)
        #expect(info.kind == .image && info.imageSize == PixelSize(320, 200) && info.formatName == kind.uppercased())
        let result = try await convert(source, ConversionSettings(format: .webp, image: ImageSettings(resize: .percent(50))), FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 1)), folder: folder).result
        #expect(result.size == PixelSize(80, 100))
        if kind != "xbm" { #expect(color(try picture(result.file), 0.5, 0.5)[0] > 240) }
        #expect(await tools.smallCopy(of: source, info: info, longSide: 100)?.width == 100)
    }
}
