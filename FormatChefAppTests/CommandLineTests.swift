@testable import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

@MainActor
@Suite(.serialized)
struct CommandLineTests {
    let folder: Folder
    init() throws { folder = try Folder() }

    /// What it wrote, what it complained about, and how it ended.
    func run(_ arguments: String..., watched: Bool = false) async -> (out: [String], errors: String, status: Int32) { await run(arguments, watched: watched) }

    func run(_ arguments: [String], watched: Bool = false) async -> (out: [String], errors: String, status: Int32) {
        var out: [String] = [], errors = ""
        var tool = CommandLineTool(support: folder.file("Support"), presets: Preset.builtIn + [Preset(name: "For Mum", settings: Preset.builtIn("flac")!.settings)], usual: { .initial(for: $0) })
        (tool.isWatched, tool.write, tool.complain) = (watched, { out.append($0) }, { errors += $0 })
        let status = await tool.run(arguments)
        return (out, errors, status)
    }

    func make(_ name: String, _ arguments: String) async throws -> String {
        let file = folder.file(name)
        let exit = try await ToolProcess(AppPaths.tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y"] + arguments.split(separator: " ").map(String.init) + [file.path]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
        return file.path
    }

    func film(_ name: String) async throws -> String { try await make(name, "-f lavfi -i testsrc2=s=640x360:r=25:d=2 -f lavfi -i sine=440:d=2 -c:v h264_videotoolbox -b:v 2M -c:a aac_at") }

    // MARK: - What is typed

    @Test func whatIsTypedIsUnderstood() throws {
        let request = try CommandLineRequest(["a.mov", "--to=.JPG", "-o", "out", "--under", "1.5 MB", "--keep-dates", "-y", "--", "-b.mov"])
        #expect(request.files == ["a.mov", "-b.mov"] && request.format == "jpg" && request.output == "out" && request.under == 1_500_000 && request.keepsDates && request.agrees)
        #expect(try CommandLineRequest([]).action == .help && CommandLineRequest(["--list"]).action == .list && CommandLineRequest(["--version", "a"]).action == .version)
        for wrong in [["--to", "mp4"], ["a", "--to"], ["a", "--to", "docx"], ["a", "--to", "mp4", "--preset", "mp3"], ["a", "--under", "many"], ["a", "--under", "-5MB"], ["a", "--what"], ["a", "--quality", "101"], ["a", "--size", "big"], ["a", "--size", "0"], ["a", "--at", "soon"], ["a", "--track", "0"]] {
            #expect(throws: CommandLineRequest.Mistake.self, "\(wrong)") { try CommandLineRequest(wrong) }
        }
    }

    @Test func aFormatMeansWhatFitsTheFile() throws {
        let film = MediaInfo(kind: .video, video: VideoStream(codec: "h264", size: PixelSize(1920, 1080)), audio: [AudioStream(codec: "aac")]), picture = MediaInfo(kind: .image, imageSize: PixelSize(100, 100))
        func settings(_ info: MediaInfo, _ arguments: String...) throws -> ConversionSettings { try CommandLineRequest(["a"] + arguments).settings(for: info, presets: Preset.builtIn, usual: .initial(for: info.kind)).settings }
        #expect(try settings(film, "--to", "webp").format == .animatedWebP && settings(picture, "--to", "webp").format == .webp)
        #expect(try settings(film, "--to", "m4a").format == .m4a && settings(film, "--to", "alac").format == .alac && settings(picture, "--to", "tif").format == .tiff)
        let mov = try settings(film, "--to", "mov")
        #expect(mov.format == .mov && mov.video.codec == .h264 && mov.video.keepsMatchingVideo)
        #expect(try settings(film, "--under", "10MB").video.rate == .targetSize(10_000_000) && settings(picture, "--under", "200kb").image.maxBytes == 200_000)
        #expect(try settings(film, "--quality", "best").video.rate == .quality(.best) && settings(picture, "--quality", "55", "--size", "800").image == ImageSettings(resize: .longSide(800), quality: 55))
        // What is asked for besides has to be done, also to a film that would fit as it is.
        #expect(try !settings(film, "--size", "480").video.keepsMatchingVideo)
        // What moves gives one picture of itself: at the moment asked for, or a little after its start, which is often black.
        var long = film, short = film
        (long.duration, short.duration) = (90, 3)
        let still = try settings(long, "--to", "jpg", "--quality", "70", "--size", "800")
        #expect(still.format == .jpeg && still.frames?.mode == .moment(5) && still.image == ImageSettings(resize: .longSide(800), quality: 70))
        #expect(try settings(film, "--to", "png", "--at", "1:02.5").frames?.mode == .moment(62.5) && settings(long, "--to", "tif", "--at=0").frames?.mode == .moment(0))
        #expect(try settings(short, "--to", "jpg").frames?.mode == .moment(1) && settings(film, "--to", "jpg").frames?.mode == .moment(0))
        let talk = MediaInfo(kind: .video, video: VideoStream(codec: "h264", size: PixelSize(1920, 1080)), subtitles: [SubtitleStream(index: 3, codec: "subrip"), SubtitleStream(index: 5, codec: "hdmv_pgs_subtitle"), SubtitleStream(index: 6, codec: "ass")])
        func track(_ arguments: String...) throws -> Int? { let request = try CommandLineRequest(["a"] + arguments); return try request.subtitleTrack(of: talk, for: request.settings(for: talk, presets: Preset.builtIn, usual: .initial(for: .video)).settings) }
        #expect(try track("--to", "srt") == nil && track("--to", "srt", "--track", "1") == 3 && track("--to", "vtt", "--track", "3") == 6)
        for wrong in [["--to", "srt", "--track", "2"], ["--to", "srt", "--track", "4"], ["--to", "mp4", "--track", "1"]] { #expect(throws: CommandLineRequest.Mistake.self, "\(wrong)") { try track(wrong[0], wrong[1], wrong[2], wrong[3]) } }
        for (info, wrong) in [(film, ["--to", "heic"]), (film, ["--to", "mp4", "--at", "3"]), (picture, ["--to", "jpg", "--at", "3"]), (picture, ["--to", "mp3"]), (film, ["--quality", "55"]), (picture, ["--quality", "best"]), (film, ["--to", "mp3", "--under", "1MB"]), (film, ["--preset", "nobody"]), (picture, ["--preset", "gif"])] {
            #expect(throws: CommandLineRequest.Mistake.self, "\(wrong)") { try CommandLineRequest(["a"] + wrong).settings(for: info, presets: Preset.builtIn, usual: .initial(for: info.kind)) }
        }
    }

    // MARK: - What comes of it

    @Test func filesAreConvertedAndNamed() async throws {
        let source = try await film("Phim.mov"), picture = try await make("p.png", "-f lavfi -i testsrc2=s=640x480 -frames:v 1")
        let (out, errors, status) = await run(source, picture, "--output", folder.file("new/er").path)
        #expect(status == 0 && errors.isEmpty && out.map { ($0 as NSString).lastPathComponent }.sorted() == ["Phim.mp4", "p.jpg"])
        #expect(out.allSatisfy(FileManager.default.fileExists(atPath:)))
        #expect(await run(source, "--preset", "for mum").out.first?.hasSuffix("Phim.flac") == true)
        // Nothing of its own stays.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.file("Support").path).filter { $0.hasSuffix("json") }.isEmpty)
    }

    @Test func oneThatFailsDoesntStopTheOthers() async throws {
        let source = try await film("a.mov")
        try folder.write("b.mov", "not a film")
        let (out, errors, status) = await run(folder.file("gone.mov").path, folder.file("b.mov").path, source, "--to", "mp3")
        #expect(status == 1 && out.count == 1 && errors.contains("gone.mov: There is no such file.") && errors.contains("b.mov: "))
        #expect(await run("--what").status == 2)
    }

    @Test func aFilmGivesOnePictureAndTheSubtitlesAskedFor() async throws {
        let source = try await make("Phim.mov", "-f lavfi -i testsrc2=s=640x360:r=25:d=4 -c:v h264_videotoolbox -b:v 2M")
        let (out, errors, status) = await run(source, "--to", "jpg", "--at", "3.5")
        #expect(status == 0 && errors.isEmpty && out.count == 1 && out[0].hasSuffix("/Phim.jpg"))
        #expect(ImageConverter.inspect(URL(fileURLWithPath: out.first ?? ""))?.imageSize == PixelSize(640, 360))
        // A second one gets a name of its own, and a moment after the end has no picture.
        #expect(await run(source, "--to", "jpg").out.first?.hasSuffix("/Phim 2.jpg") == true)
        let late = await run(source, "--to", "png", "--at", "9")
        #expect(late.status == 1 && late.out.isEmpty && late.errors.contains("Phim.mov: "))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasPrefix("Phim") }.sorted() == ["Phim 2.jpg", "Phim.jpg", "Phim.mov"])

        try folder.write("vi.srt", "1\n00:00:01,000 --> 00:00:02,000\nXin chào\n")
        try folder.write("en.srt", "1\n00:00:01,000 --> 00:00:02,000\nHello\n")
        let talk = try await make("talk.mkv", "-f lavfi -i testsrc2=s=320x180:r=25:d=3 -i \(folder.file("vi.srt").path) -i \(folder.file("en.srt").path) -map 0 -map 1 -map 2 -c:v h264_videotoolbox -b:v 1M -c:s srt")
        func text(_ arguments: String...) async throws -> String { try String(contentsOfFile: try #require(await run([talk, "--to", "srt"] + arguments).out.first), encoding: .utf8) }
        let (first, second, again) = (try await text(), try await text("--track", "2"), try await text("--track=1"))
        #expect(first.contains("Xin chào") && second.contains("Hello") && again.contains("Xin chào"))
        let none = await run(talk, "--to", "srt", "--track", "3")
        #expect(none.status == 1 && none.errors.contains("talk.mkv: it has 2 subtitle tracks, not 3"))
    }

    /// A name nobody knows is typed wrong, whatever the files are; and nothing points at a window that isn't there.
    @Test func whatIsSaidFitsTheCommandLine() async throws {
        let picture = try await make("p.png", "-f lavfi -i testsrc2=s=640x480 -frames:v 1")
        let unknown = await run(picture, "--preset", "nobody")
        #expect(unknown.status == 2 && unknown.out.isEmpty && unknown.errors.contains("There is no preset “nobody”") && unknown.errors.contains("--help"))
        let small = await run(picture, "--to", "jpg", "--under", "60")
        // Not the advice for a film, to cut it shorter or leave out the sound.
        #expect(small.status == 1 && small.errors.contains(Words.reason(.pictureCannotReachSize(bytes: 60))) && Words.reason(.pictureCannotReachSize(bytes: 60)) != Words.reason(.cannotReachSize(bytes: 60)))
        let locked = folder.file("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let refused = await run(picture, "--to", "jpg", "--output", locked.path)
        #expect(refused.status == 1 && refused.errors.contains("Nothing can be written in “locked”. Choose another folder with --output.") && !refused.errors.contains("below"))
    }

    @Test func itSaysHowFarItIsOnlyToSomebodyWatching() async throws {
        let source = try await film("a.mov")
        #expect(await run(source, "--to", "webm", watched: true).errors.contains("% a.mov"))
        #expect(await run(source, "--to", "webm", "--quiet").out.isEmpty)
    }

    @Test func aGreatManyPicturesNeedAYes() async throws {
        let source = try await make("long.mov", "-f lavfi -i color=red:s=64x36:r=100:d=51 -c:v h264_videotoolbox -b:v 200k")
        let (out, errors, status) = await run(source, "--preset", "every-frame")
        #expect(status == 1 && out.isEmpty && errors.contains("--yes"))
        let agreed = await run(source, "--preset", "every-frame", "--yes")
        #expect(agreed.status == 0 && agreed.out.count == 1)
    }

    @Test func theListHasEverything() async {
        let (out, _, status) = await run("--list"), text = out.joined(separator: "\n")
        #expect(status == 0 && OutputFormat.allCases.allSatisfy { text.contains($0.fileExtension) } && text.contains("under-25-mb") && text.contains("For Mum"))
        #expect(await run("--help").out.first?.contains("Usage") == true)
    }

    /// The way in from Terminal, through a link like the one Settings tells to make.
    @Test func theScriptFindsTheAppThroughLinks() async throws {
        let script = try #require(Bundle.main.url(forResource: "formatchef", withExtension: nil)), link = folder.file("formatchef"), second = folder.file("fc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        try FileManager.default.createSymbolicLink(atPath: second.path, withDestinationPath: "formatchef")
        let process = Process(), pipe = Pipe()
        (process.executableURL, process.arguments, process.standardOutput) = (second, ["--version"], pipe)
        // Not a second host of these tests.
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.url.path]
        try process.run()
        let data = try await Task.detached { try pipe.fileHandleForReading.readToEnd() }.value
        #expect(String(decoding: data ?? Data(), as: UTF8.self).hasPrefix("FormatChef "))
    }

    @Test func controlCLeavesNothingHalfWritten() async throws {
        let script = try #require(Bundle.main.url(forResource: "formatchef", withExtension: nil))
        let source = try await make("long.mov", "-f lavfi -i testsrc2=s=1920x1080:r=30:d=30 -c:v h264_videotoolbox -b:v 8M")
        let names = { try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.contains("partial") } }
        let process = Process()
        (process.executableURL, process.arguments) = (script, [source, "--preset", "smallest", "--quiet"])
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.url.path]
        try process.run()
        let start = ContinuousClock.now
        while try names().isEmpty, process.isRunning, .now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try !names().isEmpty)
        process.interrupt()
        while process.isRunning, .now - start < .seconds(30) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(process.terminationStatus == 130)
        #expect(try names().isEmpty)
    }
}
