import Foundation
import Testing
@testable import FormatChefCore

/// The command for a film made of pictures.
struct SequencePlanTests {
    private func options(_ size: PixelSize = PixelSize(4000, 3000), count: Int = 300, _ change: (inout SequenceSettings) -> Void = { _ in }) -> FileOptions {
        let span = PictureSequence.Span(first: "1.jpg", last: "9.jpg", size: size)
        let pictures = PictureSequence(id: UUID(), source: URL(fileURLWithPath: "/Photos/Beach"), cover: URL(fileURLWithPath: "/Photos/Beach/1.jpg"), name: "Beach", count: count, bytes: 0, rawBytes: 0, byName: span, undated: 0, shapes: [:], missing: .init(), unreadable: .init(), rawCount: 0, otherFiles: 0)
        var options = FileOptions()
        options.sequence = SequenceOptions(pictures: pictures)
        change(&options.sequence!.settings)
        return options
    }

    private func plan(_ settings: ConversionSettings, _ options: FileOptions) throws -> CommandPlan {
        try CommandPlanner.plan(source: options.sequence!.pictures.source, info: .sequence(options.sequence!), settings: settings, options: options, chip: .appleSilicon)
    }

    private func video(_ codec: VideoCodec, format: OutputFormat = .mov, maxShortSide: Int? = nil, maxFrameRate: Double? = nil, keepsTransparency: Bool? = nil) -> ConversionSettings {
        ConversionSettings(format: format, video: VideoSettings(codec: codec, maxShortSide: maxShortSide, maxFrameRate: maxFrameRate, keepsTransparency: keepsTransparency))
    }

    @Test func framesComeThroughThePipe() throws {
        let plan = try plan(video(.hevc, format: .mp4, maxShortSide: 2160), options())
        #expect(plan.frames == FrameShape(size: PixelSize(2880, 2160), pixels: .nv12) && plan.outputSize == PixelSize(2880, 2160))
        #expect(plan.value("-pixel_format") == "nv12" && plan.value("-video_size") == "2880x2160" && plan.value("-framerate") == "30" && plan.values("-i") == ["pipe:0"])
        #expect(plan.value("-f") == "rawvideo" && plan.value("-protocol_whitelist") == "file,pipe,fd")
        // No path of the user's is anywhere in it, and nothing touches the colours again.
        #expect(plan.value("-vf") == "\(ColorRules.filmLabel),format=nv12" && !plan.arguments.contains { $0.contains("Photos") })
        #expect(plan.duration == 10 && plan.frameRate == 30 && plan.frameCount == 300 && plan.encodesVideo && !plan.copiesVideo)
        #expect(plan.value("-tag:v") == "hvc1" && plan.value("-g") == "240")
    }

    @Test func everyBuiltInPresetForFilmsTakesPicturesOrSaysNo() throws {
        for preset in Preset.builtIn {
            let options = options(), accepts = preset.settings.accepts(.sequence(options.sequence!))
            #expect(accepts == (["plays-everywhere", "smaller", "smallest", "older-devices", "editing", "transparent", "web", "transparent-web", "avi", "ts", "gif", "animated-webp", "apng"].contains(preset.id)), "\(preset.id)")
            if accepts {
                let plan = try plan(preset.settings, options)
                #expect(plan.frames != nil && plan.frameCount == 300 && plan.duration == 10, "\(preset.id)")
            } else {
                #expect(throws: ConversionFailure.self) { try self.plan(preset.settings, options) }
            }
        }
    }

    @Test(arguments: [(0.5, 30.0, 18_000), (12, 30, 750), (23.9, 30, 377), (24, 24, 300), (25, 25, 300), (60, 60, 300)])
    func fewPicturesASecondAreHeld(rate: Double, frames: Double, count: Int) throws {
        let plan = try plan(video(.h264), options { $0.speed = .picturesPerSecond(rate) })
        #expect(Double(plan.value("-framerate")!) == rate && plan.frameRate == frames && plan.frameCount == count)
        #expect(plan.value("-vf")!.contains("fps=30") == (rate < 24) && abs(plan.duration! - 300 / rate) < 0.001)
    }

    /// What can't be that fast becomes a longer film.
    @Test func noPictureIsEverLeftOut() throws {
        let fast = options(count: 1000) { $0.speed = .length(1) }
        let film = try plan(video(.h264), fast)
        #expect(film.value("-framerate") == "60" && film.frameCount == 1000 && abs(film.duration! - 16.667) < 0.001)
        let older = try plan(video(.h264, maxFrameRate: 30), fast)
        #expect(older.value("-framerate") == "30" && older.frameCount == 1000 && abs(older.duration! - 33.333) < 0.001 && !older.value("-vf")!.contains("fps="))
        let gif = try plan(ConversionSettings(format: .gif), fast)
        #expect(gif.value("-framerate") == "50" && gif.duration == 20 && !gif.value("-filter_complex")!.contains("fps="))
        // A preset's own speed is for films.
        var twice = video(.h264)
        twice.speed = 2
        #expect(try plan(twice, options()).duration == 10 && !plan(twice, options()).value("-vf")!.contains("setpts"))
    }

    @Test(arguments: [
        (VideoCodec.h264, PixelSize(4000, 3000), PixelSize(3536, 2652)), (.h264, PixelSize(3000, 4000), PixelSize(2652, 3536)), (.h264, PixelSize(4096, 2304), PixelSize(4096, 2304)),
        (.h264, PixelSize(3840, 2160), PixelSize(3840, 2160)), (.h264, PixelSize(12_000, 2000), PixelSize(4096, 682)), (.hevc, PixelSize(6000, 4000), PixelSize(6000, 4000)),
        (.hevc, PixelSize(12_000, 9000), PixelSize(6868, 5152)), (.proRes, PixelSize(20_000, 5000), PixelSize(8192, 2048)), (.h264, PixelSize(1001, 667), PixelSize(1000, 666)), (.hevc, PixelSize(1, 1), PixelSize(2, 2)),
    ])
    func framesFitTheEncoder(codec: VideoCodec, picture: PixelSize, frame: PixelSize) throws {
        let size = try #require(try plan(video(codec), options(picture)).frames?.size), blocks = ((size.width + 15) / 16) * ((size.height + 15) / 16)
        #expect(size.longSide <= (codec == .h264 ? 4096 : 8192) && blocks <= (codec == .h264 ? 36_864 : 138_240) && size.width % 2 == 0 && size.height % 2 == 0)
        #expect(abs(size.width - frame.width) <= 20 && abs(size.height - frame.height) <= 20, "\(size)")
    }

    @Test func theShapeAndTheTurn() throws {
        let wide = try plan(video(.h264, maxShortSide: 1080), options { $0.shape = .wide; $0.fillsFrame = true })
        #expect(wide.frames == FrameShape(size: PixelSize(1920, 1080), pixels: .nv12, fills: true))
        var turned = video(.h264, maxShortSide: 1080)
        turned.video.rotation = 90
        let plan = try plan(turned, options())
        #expect(plan.frames?.size == PixelSize(1440, 1080) && plan.outputSize == PixelSize(1080, 1440) && plan.value("-vf")!.contains("transpose=clock"))
    }

    @Test func whatIsSeeThrough() throws {
        let plain = try plan(video(.proRes), options()), clear = try plan(video(.proRes, keepsTransparency: true), options())
        #expect(plain.frames?.pixels == .bgra && plain.frames?.keepsAlpha == false && plain.value("-vf")!.hasSuffix("format=p210le") && plain.value("-c:v") == "prores_videotoolbox")
        #expect(clear.frames?.keepsAlpha == true && clear.value("-vf")!.hasSuffix("format=yuva444p10le") && clear.value("-c:v") == "prores_ks" && clear.value("-profile:v") == "4")
        for format in [OutputFormat.gif, .animatedWebP, .apng] {
            let plan = try plan(ConversionSettings(format: format), options())
            #expect(plan.frames == FrameShape(size: PixelSize(480, 360), pixels: .bgra, keepsAlpha: true))
            #expect(plan.value(format == .apng ? "-plays" : "-loop") == "0")
        }
    }

    @Test func brightnessIsEvenedOutBeforePicturesAreHeld() throws {
        let filters = try #require(try plan(video(.h264), options { $0.smoothsBrightness = true; $0.speed = .picturesPerSecond(5) }).value("-vf"))
        let smooth = try #require(filters.range(of: "deflicker=mode=pm:size=10")), hold = try #require(filters.range(of: "fps=30"))
        #expect(smooth.lowerBound < hold.lowerBound)
        for settings in [video(.proRes), video(.proRes, keepsTransparency: true), ConversionSettings(format: .gif), ConversionSettings(format: .animatedWebP), ConversionSettings(format: .apng)] {
            let plan = try plan(settings, options { $0.smoothsBrightness = true }), text = try #require(plan.value("-vf") ?? plan.value("-filter_complex"))
            // In the colours of video already: ffmpeg would choose others by itself.
            #expect(text.range(of: "out_color_matrix=bt709")!.lowerBound < text.range(of: "deflicker")!.lowerBound)
        }
    }

    @Test func anotherFilesSoundIsAsLongAsTheFilm() throws {
        var options = options()
        options.audio = .replace(URL(fileURLWithPath: "/Music/song.m4a"))
        let plan = try plan(video(.h264, format: .mp4), options)
        #expect(plan.values("-i") == ["pipe:0", "/Music/song.m4a"] && plan.values("-map") == ["0:0", "1:a:0"] && plan.values("-t") == ["10.000000"])
    }

    /// What was chosen for a film has no meaning here.
    @Test func picturesGoInWhole() throws {
        var options = options()
        options.cut = TimeRangeCut(start: 1, end: 2, mode: .fast)
        options.crop = CropArea(x: 0, y: 0, width: 0.5, height: 0.5)
        options.parts = [TimeRangeCut(start: 1, end: 2)]
        let request = ConversionRequest(source: URL(fileURLWithPath: "/Photos/Beach"), info: .sequence(options.sequence!), settings: video(.h264), options: options)
        #expect(request.duration == 10 && request.options.cut == nil && request.options.crop == nil && request.info.pictureCount == 300)
        #expect(request.destination.path == "/Photos" && request.baseName(size: nil) == "Beach")
    }

    /// Films are made as before.
    @Test func movingPicturesOfAFilm() throws {
        let plan = try CommandPlanner.plan(source: URL(fileURLWithPath: "/a.mp4"), info: .film(), settings: ConversionSettings(format: .apng))
        #expect(plan.value("-vf")!.hasSuffix("scale,format=rgb24,setparams=color_trc=iec61966-2-1") && plan.value("-c:v") == "apng" && plan.value("-plays") == "0" && plan.arguments.suffix(2) == ["-f", "apng"] && plan.frames == nil)
        var seeThrough = MediaInfo.film("prores")
        seeThrough.video?.pixelFormat = "yuva444p12le"
        let glass = try CommandPlanner.plan(source: URL(fileURLWithPath: "/a.mov"), info: seeThrough, settings: ConversionSettings(format: .apng))
        #expect(glass.value("-vf")!.contains("format=rgba,"))
        let clear = try CommandPlanner.plan(source: URL(fileURLWithPath: "/a.mov"), info: .film("prores"), settings: video(.proRes, keepsTransparency: true))
        #expect(clear.value("-vf")!.hasSuffix("format=yuva444p10le") && clear.value("-c:v") == "prores_ks")
    }

    @Test func settingsOfOlderVersionsAreStillRead() throws {
        let old = #"{"codec":"proRes","rate":{"quality":{"_0":"standard"}},"rotation":0,"keepsMatchingVideo":false,"keepsHDR":true}"#
        #expect(try JSONDecoder().decode(VideoSettings.self, from: Data(old.utf8)) == VideoSettings(codec: .proRes, keepsHDR: true))
    }
}
