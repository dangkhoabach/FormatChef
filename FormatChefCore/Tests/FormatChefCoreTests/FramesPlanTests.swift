import Foundation
import Testing
@testable import FormatChefCore

/// What is asked of ffmpeg for pictures out of a film, and how many are promised.
struct FramesPlanTests {
    private let source = URL(fileURLWithPath: "/films/Film.mp4")

    private func plan(_ mode: FrameSettings.Mode, _ format: OutputFormat = .png, _ info: MediaInfo = .film(), quality: Int = 80, keepsDepth: Bool? = nil, options: FileOptions = FileOptions()) throws -> CommandPlan {
        try CommandPlanner.plan(source: source, info: info, settings: ConversionSettings(format: format, image: ImageSettings(quality: quality), frames: FrameSettings(mode: mode, keepsDepth: keepsDepth)), options: options)
    }

    private func count(_ mode: FrameSettings.Mode, _ info: MediaInfo = .film(), _ options: FileOptions = FileOptions(), inFile: Int? = nil) -> Int? {
        FramesPlanner.count(info, settings: ConversionSettings(format: .png, frames: FrameSettings(mode: mode)), options: options, inFile: inFile)
    }

    private func parts(_ ranges: Range<Double>...) -> FileOptions { FileOptions(parts: ranges.map { TimeRangeCut(start: $0.lowerBound, end: $0.upperBound) }) }

    @Test func eachWayOfChoosingHasItsFilter() throws {
        #expect(try plan(.every).value("-vf")! == "scale,format=yuv444p12le,scale=flags=full_chroma_int,format=rgb24,setparams=color_trc=iec61966-2-1")
        #expect(try plan(.oneIn(10)).value("-vf")!.hasPrefix("select='not(mod(n,10))',scale"))
        #expect(try plan(.oneIn(1)).value("-vf")! == plan(.every).value("-vf")!)
        #expect(try plan(.perSecond(0.5)).value("-vf")!.contains("floor((t+0.002)*0.500000)"))
        #expect(try plan(.scenes(0.3)).value("-vf")!.hasPrefix("select='eq(n,0)+gt(scene,0.300000)',"))
        let keys = try plan(.keyFrames)
        #expect(keys.arguments.firstIndex(of: "-skip_frame")! < keys.arguments.firstIndex(of: "-i")! && keys.value("-vf")!.hasPrefix("select='key',"))
        let one = try plan(.moment(12.5), options: FileOptions(cut: TimeRangeCut(start: 1, end: 2)))
        #expect(one.values("-ss") == ["12.500000"] && one.value("-frames:v") == "1" && one.value("-t") == nil && one.duration == nil)
        // At the very end there is still a last frame; beyond it there is nothing.
        #expect(try plan(.moment(60)).value("-ss") == "59.966667" && plan(.moment(70)).value("-ss") == "70.000000")
        #expect(try plan(.every).arguments.suffix(2) == ["-f", "image2"] && plan(.every).value("-fps_mode") == "passthrough")
    }

    @Test func eachFormatIsWrittenItsOwnWay() throws {
        #expect(try plan(.every, .jpeg).value("-q:v") == "4")
        #expect(try plan(.every, .jpeg, quality: 100).value("-q:v") == "2" && plan(.every, .jpeg, quality: 1).value("-q:v") == "31")
        #expect(try plan(.every, .webp, quality: 70).value("-quality") == "70")
        #expect(try plan(.every, .png).value("-vf")!.hasSuffix("format=rgb24,setparams=color_trc=iec61966-2-1") && plan(.every, .tiff).value("-vf")!.hasSuffix("format=rgb24"))
        let deep = MediaInfo.film("hevc", bitDepth: 10)
        #expect(try plan(.every, .png, deep).value("-vf")!.contains("format=rgb24") && plan(.every, .png, deep, keepsDepth: true).value("-vf")!.contains("format=rgb48be"))
        #expect(try plan(.every, .tiff, deep, keepsDepth: true).value("-vf")!.hasSuffix("format=rgb48le") && plan(.every, .jpeg, deep, keepsDepth: true).value("-vf")!.hasSuffix("format=yuvj420p"))
        // There is nothing to keep.
        #expect(try plan(.every, .png, keepsDepth: true).value("-vf")!.contains("format=rgb24"))
        // Red, green and blue already: nothing to enlarge.
        var drawn = MediaInfo.film("png")
        drawn.video?.pixelFormat = "rgb24"
        #expect(try plan(.every, .png, drawn).value("-vf")!.hasPrefix("scale=flags=accurate_rnd+full_chroma_int,format=rgb24"))
        var clear = MediaInfo.film("prores")
        clear.video?.pixelFormat = "yuva444p10le"
        #expect(try plan(.every, .png, clear).value("-vf")!.contains("format=rgba,") && plan(.every, .webp, clear).value("-vf")!.hasSuffix("format=yuva420p"))
        for format in [OutputFormat.heic, .avif, .jxl] { #expect(throws: ConversionFailure.noVideo) { try plan(.every, format) } }
    }

    /// The exact filter where it can be used, the long way round everywhere else.
    @Test func jpegAndWebPGetTheirOwnCoding() throws {
        func filters(_ space: String?, _ size: PixelSize = PixelSize(1920, 1080), _ format: OutputFormat = .jpeg, pixels: String = "yuv420p", transfer: String? = nil) throws -> String {
            var film = MediaInfo.film("h264", size, transfer: transfer)
            film.video?.colorSpace = space
            film.video?.pixelFormat = pixels
            return try plan(.every, format, film).value("-vf")!
        }
        func exact(_ space: String, _ range: String = "pc") -> String { "colorspace=ispace=\(space):iprimaries=bt709:itrc=bt709:space=smpte170m:primaries=bt709:trc=bt709:range=\(range):format=yuv420p," }
        let long = "scale=out_color_matrix=bt601:out_range=pc:flags=accurate_rnd,format=yuv420p10le,scale=flags=accurate_rnd,format=yuvj420p"
        for space in ["bt709", "smpte170m", "bt470bg", "smpte240m", "bt2020nc"] { #expect(try filters(space) == exact(space) + "format=yuvj420p") }
        #expect(try filters("bt709", .init(1920, 1080), .webp) == exact("bt709", "tv") + "format=yuv420p")
        #expect(try filters("unknown") == "setparams=colorspace=bt709," + exact("bt709") + "format=yuvj420p" && filters("unknown", PixelSize(720, 576)) == exact("smpte170m") + "format=yuvj420p")
        #expect(try filters("bt2020nc", transfer: "smpte2084").hasSuffix(exact("bt709") + "format=yuvj420p"))
        #expect(try filters(nil) == long && filters("ycgco") == long && filters("bt709", PixelSize(1279, 720)) == long && filters("gbr", pixels: "gbrp") == long)
        #expect(try filters("bt709", .init(1920, 1080), .webp, pixels: "yuva444p10le") == long.replacing("=pc", with: "=tv").replacing("yuv420p10le", with: "yuva420p10le").replacing("yuvj420p", with: "yuva420p"))
    }

    @Test func theFilmIsShownAsItShouldBe() throws {
        var film = MediaInfo.film(transfer: "arib-std-b67")
        let hdr = try plan(.every, .png, film)
        #expect(hdr.value("-vf")!.contains("scale_vt=color_matrix=bt709") && hdr.value("-init_hw_device") == "videotoolbox=gpu")
        film = .film()
        film.video?.isInterlaced = true
        #expect(try plan(.oneIn(5), .png, film).value("-vf")!.hasPrefix("bwdif=mode=send_frame,select=") && plan(.keyFrames, .png, film).value("-vf")!.contains("estdif=mode=frame"))
        film = .film()
        film.video?.colorSpace = "unknown"
        #expect(try plan(.every, .png, film).value("-vf")!.hasPrefix("setparams=colorspace=bt709,"))
        film.video?.hasSquarePixels = false
        #expect(try plan(.every, .png, film).value("-vf")!.contains("scale=1920:1080:flags=lanczos,setsar=1"))

        var settings = ConversionSettings(format: .jpeg, image: ImageSettings(resize: .longSide(960)), ffmpegArguments: "-vf hue=s=0", frames: FrameSettings())
        let half = try CommandPlanner.plan(source: source, info: .film(), settings: settings, options: FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 1)))
        #expect(half.outputSize == PixelSize(853, 960) && half.value("-vf")!.contains("scale=853:960") && half.value("-vf")!.contains("hue=s=0,scale=out_color_matrix=bt601:out_range=pc:flags=accurate_rnd,format=yuv420p10le,"))
        settings.speed = 4
        #expect(try CommandPlanner.plan(source: source, info: .film(), settings: settings).duration == 60)
    }

    @Test func partsFollowEachOther() throws {
        let one = try plan(.every, options: FileOptions(cut: TimeRangeCut(start: 5, end: 7)))
        #expect(one.value("-ss") == "5.000000" && one.value("-t") == "2.000000" && one.duration == 2 && !one.value("-vf")!.contains("select"))
        let two = try plan(.perSecond(1), options: parts(20..<22, 5..<7, 6..<8))
        #expect(two.value("-ss") == "5.000000" && two.value("-t") == "17.000000" && two.duration == 5)
        #expect(two.value("-vf")!.hasPrefix("select='gte(t,0.000000)*lt(t,3.000000)+gte(t,15.000000)*lt(t,17.000000)',setpts='PTS-(gte(T,15.000000)*12.000000)/TB',select='isnan"))
    }

    @Test func thePromisedNumberIsRight() {
        #expect(count(.every) == 1800 && count(.every, inFile: 1795) == 1795 && count(.oneIn(7)) == 258 && count(.oneIn(7), inFile: 1) == 1)
        #expect(count(.perSecond(1)) == 60 && count(.perSecond(0.1)) == 6 && count(.perSecond(500)) == 1800 && count(.moment(3)) == 1)
        #expect(count(.keyFrames) == nil && count(.scenes(0.3)) == nil)
        let cut = FileOptions(cut: TimeRangeCut(start: 7.5, end: 9))
        #expect(count(.every, .film(), cut) == 45 && count(.perSecond(2), .film(), cut) == 3)
        #expect(count(.every, .film(), FileOptions(cut: TimeRangeCut(start: 59, end: 80))) == 30 && count(.every, .film(), FileOptions(cut: TimeRangeCut(start: 70, end: 80))) == 0)
        #expect(count(.every, .film(), parts(1..<2, 4..<6)) == 90 && count(.perSecond(1), .film(), parts(1..<2, 4..<6)) == 3)
        #expect(count(.every, .film(frameRate: 24000 / 1001.0)) == 1439)
    }

    @Test func namesHaveRoomForTheLastNumber() {
        func pattern(_ name: String, _ count: Int?) -> String { FramesPlanner.pattern(name, count: count, format: .jpeg) }
        #expect(pattern("Film", 60) == "./Film-%04d.jpg" && pattern("Film", 216_000) == "./Film-%06d.jpg" && pattern("Film", nil) == "./Film-%06d.jpg")
        #expect(pattern("50% off", 9999) == "./50%% off-%04d.jpg" && pattern("-y", 10_000) == "./-y-%05d.jpg")
        #expect(pattern(String(repeating: "ệ", count: 200), 5).dropLast("-%04d.jpg".count).utf8.count <= 247)
    }

    @Test func momentsToTryLieInTheParts() {
        #expect(FramesPlanner.samplePoints(2, duration: 60, options: FileOptions()) == [15, 45])
        let points = FramesPlanner.samplePoints(12, duration: 60, options: parts(1..<2, 40..<42))
        #expect(points.count == 12 && points.count { (1..<2).contains($0) } == 4 && points.allSatisfy { (1..<2).contains($0) || (40..<42).contains($0) })
    }
}

/// Folders are made, named and removed as carefully as files.
struct FolderPlacementTests {
    private func pictures(_ folder: URL, _ names: String...) throws -> URL {
        let made = OutputPlacement.temporaryURL(in: folder)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
        for name in names { try Data(name.utf8).write(to: made.appendingPathComponent(name)) }
        return made
    }

    /// `DISK` names a folder on another kind of disk to try as well.
    static let places: [URL?] = [nil] + (ProcessInfo.processInfo.environment["DISK"].map { [URL(fileURLWithPath: $0)] } ?? [])

    @Test(arguments: places) func aFolderNeverTakesThePlaceOfAnything(place: URL?) throws {
        let own = try Folder(), folder = place?.appendingPathComponent(UUID().uuidString) ?? own.url
        defer { if place != nil { try? FileManager.default.removeItem(at: folder) } }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Film"), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appendingPathComponent("Film/mine.txt"))
        // An empty one is somebody's too, and so is a file.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Film 2"), withIntermediateDirectories: false)
        try Data().write(to: folder.appendingPathComponent("Film 3"))
        let placed = try OutputPlacement.place(try pictures(folder, "a", "b"), base: "Film", fileExtension: "", folder: folder)
        #expect(placed.lastPathComponent == "Film 4")
        #expect(try FileManager.default.contentsOfDirectory(atPath: placed.path).filter { !$0.hasPrefix("._") }.sorted() == ["a", "b"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Film").path).filter { !$0.hasPrefix("._") } == ["mine.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Film 2").path).isEmpty)
    }

    @Test func onlyWhatIsRightInsideIsRemoved() throws {
        let folder = try Folder(), files = folder.temporaryFiles, outside = folder.file("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data("mine".utf8).write(to: outside.appendingPathComponent("mine.txt"))
        let plain = try pictures(folder.url, "a", "b"), odd = try pictures(folder.url, "a"), link = OutputPlacement.temporaryURL(in: folder.url)
        // A folder and a link inside it, which FormatChef never makes.
        try FileManager.default.createDirectory(at: odd.appendingPathComponent("inner"), withIntermediateDirectories: false)
        try Data("mine".utf8).write(to: odd.appendingPathComponent("inner/mine.txt"))
        try FileManager.default.createSymbolicLink(at: odd.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        for made in [plain, odd, link] {
            files.add(made)
            files.remove(made)
        }
        #expect(folder.names == [odd.lastPathComponent, "outside"].sorted())
        #expect(try FileManager.default.subpathsOfDirectory(atPath: odd.path).sorted() == ["inner", "inner/mine.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["mine.txt"])
    }

    @Test func whatACrashLeavesIsRemovedOnlyWhenItIsOnTheList() async throws {
        let folder = try Folder(), list = folder.file("temporary.json"), ours = try pictures(folder.url, "a", "b"), notListed = try pictures(folder.url, "a"), other = folder.file("Holiday")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try Data("mine".utf8).write(to: other.appendingPathComponent("mine.jpg"))
        try JSONEncoder().encode([ours.path, other.path]).write(to: list)
        TemporaryFiles(list: list).removeLeftovers()
        // The folder goes in the background, which a busy Mac gets to late.
        let end = Date().addingTimeInterval(60)
        while try JSONDecoder().decode([String].self, from: Data(contentsOf: list)) != [], Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(folder.names == [notListed.lastPathComponent, "Holiday"].sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path) == ["mine.jpg"])
        #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: list)).isEmpty)
    }
}
