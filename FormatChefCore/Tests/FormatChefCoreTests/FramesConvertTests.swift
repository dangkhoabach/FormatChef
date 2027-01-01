import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// Takes pictures out of real films, and looks at which ones came out.
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct FramesConvertTests {
    private static let runsOnCI = ProcessInfo.processInfo.environment["CI"] != nil

    private func converter(
        _ folder: Folder, _ film: URL, _ mode: FrameSettings.Mode, _ format: OutputFormat = .png, image: ImageSettings = ImageSettings(quality: 90), keepsDepth: Bool? = nil, options: FileOptions = FileOptions(), isConfirmed: Bool = false,
        arguments: String? = nil, onProgress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> Converter {
        let settings = ConversionSettings(format: format, image: image, ffmpegArguments: arguments, frames: FrameSettings(mode: mode, keepsDepth: keepsDepth))
        return Converter(ConversionRequest(source: film, info: try await tools.inspect(film), settings: settings, options: options, isConfirmed: isConfirmed), tools: tools, temporaryFiles: folder.temporaryFiles, onProgress: onProgress)
    }

    /// The names in the folder that came out, which must be all there is besides the films.
    private func names(_ result: ConversionResult) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: result.file.path).sorted()
    }

    /// The pictures that came out: those in the folder, or the one file that a single moment gives.
    private func pictures(_ result: ConversionResult) throws -> [URL] {
        result.pictureCount == nil ? [result.file] : try names(result).map { result.file.appendingPathComponent($0) }
    }

    /// The pictures' numbers, as `Drawn.numbered` put them in.
    private func numbers(_ result: ConversionResult) throws -> [Int] {
        try pictures(result).map { file in
            let pixels = try Self.pixels(file), size = pixels.size
            func digit(_ x: Int) -> Int { Int(((pixels.at(x, size.height / 2)[0] - 20) / 30).rounded()) }
            return digit(size.width / 2 - size.shortSide * 28 / 100) * 8 + digit(size.width / 2)
        }
    }

    /// A picture in sRGB, as people see it.
    struct Pixels {
        var size: PixelSize
        var bytes: [UInt8]
        func at(_ x: Int, _ y: Int) -> [Double] { (0..<4).map { Double(bytes[(y * size.width + x) * 4 + $0]) } }
    }

    static func pixels(_ file: URL) throws -> Pixels {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil), "\(file.lastPathComponent)"), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: Drawn.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Pixels(size: PixelSize(image.width, image.height), bytes: bytes)
    }

    /// Two seconds of frames numbered from 0 to 59.
    private func numbered(_ folder: Folder) async throws -> URL {
        for number in 0..<60 { try folder.write(try Drawn.data(Drawn.numbered(number, PixelSize(320, 240)), UTType.png.identifier), String(format: "Pictures/%02d.png", number)) }
        let film = try await Film.make(folder, ConversionSettings(format: .mov, video: VideoSettings(codec: .h264, rate: .quality(.best)))).result.file
        let named = folder.file("50% đẹp: %04d 'x'.mov")
        try FileManager.default.moveItem(at: film, to: named)
        return named
    }

    @Test func exactlyTheChosenFramesComeOut() async throws {
        let folder = try Folder(), film = try await numbered(folder), before = try Fingerprint(folder.file("Pictures")), original = try Data(contentsOf: film)
        func parts(_ ranges: Range<Double>...) -> FileOptions { FileOptions(parts: ranges.map { TimeRangeCut(start: $0.lowerBound, end: $0.upperBound) }) }
        let cut = FileOptions(cut: TimeRangeCut(start: 0.5, end: 1))
        let cases: [(FrameSettings.Mode, FileOptions, [Int])] = [
            (.every, .init(), Array(0..<60)), (.oneIn(7), .init(), Array(stride(from: 0, to: 60, by: 7))), (.perSecond(1), .init(), [0, 30]), (.perSecond(0.5), .init(), [0]),
            (.perSecond(4), .init(), [0, 8, 15, 23, 30, 38, 45, 53]), (.perSecond(100), .init(), Array(0..<60)),
            (.moment(1), .init(), [30]), (.moment(2), .init(), [59]), (.moment(0), cut, [0]),
            (.every, cut, Array(15..<30)), (.oneIn(4), cut, [15, 19, 23, 27]), (.perSecond(10), cut, [15, 18, 21, 24, 27]),
            (.every, parts(1..<1.2, 0.2..<0.4), Array(6..<12) + Array(30..<36)), (.perSecond(5), parts(0.2..<0.4, 1..<1.2), [6, 30]), (.oneIn(5), parts(0.2..<0.4, 1..<1.2), [6, 11, 34]),
        ]
        for (mode, options, wanted) in cases {
            let converter = try await converter(folder, film, mode, options: options), promised = try await converter.estimatedFrames(), result = try await converter.run()
            #expect(try numbers(result) == wanted, "\(mode) \(options.keptDuration ?? 0)")
            #expect(result.size == PixelSize(320, 240) && result.breaksOffAt == nil)
            if case .moment = mode {
                // One picture is a file of its own, not a folder with one file in it.
                #expect(try result.file.lastPathComponent == "50% đẹp: %04d 'x'.png" && result.pictureCount == nil && result.bytes == Int64(Data(contentsOf: result.file).count))
            } else {
                #expect(result.file.lastPathComponent == "50% đẹp: %04d 'x'" && result.pictureCount == wanted.count)
                #expect(try names(result) == (1...wanted.count).map { String(format: "50%% đẹp: %%04d 'x'-%04d.png", $0) })
            }
            #expect(promised.files == wanted.count && promised.bytes != nil && !promised.isLarge, "\(mode): \(promised)")
            try FileManager.default.removeItem(at: result.file)
        }
        #expect(folder.names == [film.lastPathComponent, "Pictures"].sorted())
        #expect(try Fingerprint(folder.file("Pictures")) == before && Data(contentsOf: film) == original)
    }

    /// Not every decoder leaves out the frames in between when it is asked to.
    @Test(arguments: [
        ("a.mp4", ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-g", "20", "-b:v", "2M"]), ("b.mov", ["-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-g", "20", "-tag:v", "hvc1", "-b:v", "2M"]),
        ("c.webm", ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-g", "20"]), ("d.mkv", ["-c:v", "libsvtav1", "-preset", "12", "-g", "20", "-crf", "45"]), ("e.ts", ["-c:v", "mpeg2video", "-g", "20", "-b:v", "3M"]),
    ])
    func theFramesAFilmKeepsWhole(name: String, video: [String]) async throws {
        let folder = try Folder(), film = folder.file(name)
        try await makeClip(film, size: "320x180", seconds: 4, video: video, audio: nil)
        let converter = try await converter(folder, film, .keyFrames, .jpeg), promised = try await converter.estimatedFrames().files, result = try await converter.run()
        #expect((4...12).contains(result.pictureCount ?? 0) && promised == result.pictureCount, "\(promised ?? -1) \(result.pictureCount ?? -1)")
        let half = try await self.converter(folder, film, .keyFrames, .jpeg, options: FileOptions(cut: TimeRangeCut(start: 1, end: 3)))
        let some = try await half.run()
        #expect(try await half.estimatedFrames().files == some.pictureCount && some.file.lastPathComponent == film.deletingPathExtension().lastPathComponent + " 2")
    }

    @Test func eachSceneGivesOne() async throws {
        let folder = try Folder(), film = folder.file("scenes.mp4")
        let input = ["smptebars", "testsrc", "mandelbrot"].flatMap { ["-f", "lavfi", "-i", "\($0)=size=320x180:rate=30" + ($0 == "mandelbrot" ? "" : ":duration=1")] }
        try await makeClip(film, size: "320x180", seconds: 1, audio: nil, source: "testsrc2", input: input, extra: ["-filter_complex", "[3:v]trim=duration=1,setpts=PTS-STARTPTS[m];[0:v][1:v][2:v][m]concat=n=4", "-g", "30"])
        let converter = try await converter(folder, film, .scenes(0.3)), promised = try await converter.estimatedFrames(), result = try await converter.run()
        // How many scenes there are nobody knows before.
        #expect(result.pictureCount == 4 && promised == FrameEstimate(files: nil, bytes: nil))
    }

    @Test func eachFormatIsReadAsItShouldBe() async throws {
        let folder = try Folder(), film = folder.file("film.mov"), size = "320x240"
        try await makeClip(film, size: size, seconds: 0.5, video: ["-vf", "format=p010le,setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", "-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-profile:v", "main10", "-tag:v", "hvc1"], audio: nil)
        for (format, kind, depth) in [(OutputFormat.png, UTType.png, 16), (.tiff, .tiff, 16), (.jpeg, .jpeg, 8), (.webp, .webP, 8)] {
            for keepsDepth in [false, true] {
                let result = try await converter(folder, film, .oneIn(5), format, image: ImageSettings(resize: .longSide(160)), keepsDepth: keepsDepth, options: FileOptions(crop: CropArea(x: 0, y: 0, width: 1, height: 0.5))).run()
                #expect(result.pictureCount == 3 && result.size == PixelSize(160, 60))
                for name in try names(result) {
                    let source = try #require(CGImageSourceCreateWithURL(result.file.appendingPathComponent(name) as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                    #expect(CGImageSourceGetType(source) as String? == kind.identifier && name.hasSuffix("." + format.fileExtension))
                    #expect(PixelSize(image.width, image.height) == result.size && image.bitsPerComponent == (keepsDepth ? depth : 8), "\(name): \(image.bitsPerComponent)")
                }
            }
        }
    }

    /// Held upright, halves put together, pixels that are not square, frames of different lengths, HDR.
    @Test func unusualFilmsComeOutRight() async throws {
        let folder = try Folder()
        let plain = folder.file("plain.mov"), turned = folder.file("turned.mov"), halves = folder.file("halves.ts"), wide = folder.file("wide.mov"), uneven = folder.file("uneven.mkv"), hdr = folder.file("hdr.mov")
        try await makeClip(plain, seconds: 1, audio: nil)
        #expect(try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-display_rotation", "90", "-i", plain.path, "-c", "copy", turned.path]).run().succeeded)
        try await makeClip(halves, size: "720x576", rate: 25, seconds: 1, video: ["-vf", "setfield=tff", "-c:v", "mpeg2video", "-flags", "+ildct+ilme", "-b:v", "6M"], audio: nil)
        try await makeClip(wide, size: "720x576", rate: 25, seconds: 1, video: ["-vf", "setsar=64/45", "-c:v", "prores_videotoolbox", "-allow_sw", "1"], audio: nil)
        try await makeClip(uneven, seconds: 2, video: ["-vf", "select='lt(n,20)+not(mod(n,4))'", "-fps_mode", "passthrough", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "2M"], audio: nil)
        try await makeClip(hdr, seconds: 0.5, video: ["-vf", "format=p010le,setparams=color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc", "-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-profile:v", "main10", "-tag:v", "hvc1"], audio: nil)
        for (film, size, count) in [(turned, PixelSize(360, 640), 30), (halves, PixelSize(720, 576), 25), (wide, PixelSize(1024, 576), 25), (uneven, PixelSize(640, 360), 30), (hdr, PixelSize(640, 360), 15)] {
            let converter = try await converter(folder, film, .every, .jpeg), promised = try await converter.estimatedFrames().files, result = try await converter.run()
            let picture = try Self.pixels(result.file.appendingPathComponent(try names(result)[0]))
            #expect(result.pictureCount == count && picture.size == size && result.size == size, "\(film.lastPathComponent): \(result.pictureCount ?? 0) \(picture.size)")
            #expect(abs((promised ?? 0) - count) <= 1, "\(film.lastPathComponent): \(promised ?? 0)")
        }
    }

    @Test func whatIsSeeThroughStaysSo() async throws {
        let folder = try Folder(), size = PixelSize(320, 240)
        let picture = Drawn.image(size, isTransparent: true) { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5)); $0.fill(CGRect(x: 160, y: 0, width: 160, height: 240)) }
        for number in 0..<3 { try folder.write(try Drawn.data(picture, UTType.png.identifier), "Pictures/\(number).png") }
        let film = try await Film.make(folder, ConversionSettings(format: .mov, video: VideoSettings(codec: .proRes, keepsTransparency: true))).result.file
        for format in [OutputFormat.png, .tiff, .webp] {
            let result = try await converter(folder, film, .moment(0), format).run(), pixels = try Self.pixels(try pictures(result)[0])
            #expect(pixels.at(40, 120)[3] <= 2 && abs(pixels.at(240, 120)[3] - 128) <= 3 && abs(pixels.at(240, 120)[0] - 128) <= 6, "\(format): \(pixels.at(40, 120)) \(pixels.at(240, 120))")
        }
    }

    /// Plain colours look the same in the picture as in the film, whether or not the film says how they are coded.
    @Test(arguments: ["bt709", "unknown", "smpte170m", "unknown, small"], [["-c:v", "h264_videotoolbox", "-allow_sw", "1"], ["-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-tag:v", "hvc1"], ["-c:v", "prores_ks", "-profile:v", "3"]])
    func coloursStayTheSame(space: String, codec: [String]) async throws {
        let colors: [[Double]] = [[255, 255, 255], [0, 0, 0], [128, 128, 128], [200, 40, 40], [40, 180, 40], [40, 40, 200], [210, 200, 40], [40, 190, 200], [190, 50, 180], [230, 180, 150], [90, 60, 40], [20, 60, 90]]
        // Without a word about it, a film in HD is BT.709 and a smaller one BT.601.
        let isSmall = space == "unknown, small", side = isSmall ? 160 : 320
        let folder = try Folder(), film = folder.file("film.mov"), size = PixelSize(4 * side, 3 * side), matrix = space == "smpte170m" || isSmall ? "bt601" : "bt709"
        try folder.write(try Drawn.data(Drawn.image(size) { context in
            for (number, color) in colors.enumerated() {
                context.setFillColor(CGColor(srgbRed: color[0] / 255, green: color[1] / 255, blue: color[2] / 255, alpha: 1))
                context.fill(CGRect(x: number % 4 * side, y: (2 - number / 4) * side, width: side, height: side))
            }
        }, UTType.png.identifier), "patches.png")
        let label = space.hasPrefix("unknown") ? "setparams=colorspace=unknown:color_primaries=unknown:color_trc=unknown" : "setparams=colorspace=\(space):color_primaries=bt709:color_trc=bt709"
        let made = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-loop", "1", "-i", folder.file("patches.png").path, "-frames:v", "10", "-vf", "scale=out_color_matrix=\(matrix):out_range=tv:flags=accurate_rnd,format=\(codec[1] == "prores_ks" ? "yuv422p10le" : "nv12"),\(label)"] + codec + (codec[1] == "prores_ks" ? [] : EncoderChip.current == .appleSilicon ? ["-q:v", "80"] : ["-b:v", "20M"]) + [film.path]).run()
        #expect(made.succeeded, "\(made.errorLines)")
        let found = try await tools.inspect(film).video?.colorSpace
        try #require(found == (isSmall ? "unknown" : space), "\(found ?? "")")
        var most = 0.0
        for format in [OutputFormat.png, .tiff, .jpeg, .webp] {
            for keepsDepth in [false, true] where !keepsDepth || format == .png {
                let result = try await converter(folder, film, .moment(0.2), format, image: ImageSettings(quality: 100), keepsDepth: keepsDepth).run(), pixels = try Self.pixels(try pictures(result)[0])
                for (number, color) in colors.enumerated() {
                    let seen = pixels.at(number % 4 * side + side / 2, number / 4 * side + side / 2), off = zip(seen, color).map { abs($0 - $1) }.max()!
                    most = max(most, off)
                    #expect(off <= 2, "\(space) \(codec[1]) \(format): \(color) became \(seen)")
                }
            }
        }
        print("frames \(codec[1]) \(space): \(most) off at most")
    }

    /// Sizes and kinds of pixels that the exact filter doesn't take go another way, to the same colours.
    @Test(arguments: [("yuv420p", 641, 361), ("yuv411p", 640, 360), ("yuvj420p", 640, 360), ("bgr0", 640, 360), ("gray", 640, 360), ("yuv444p12le", 639, 360)])
    func anyFilmGivesPictures(pixels: String, width: Int, height: Int) async throws {
        let folder = try Folder(), film = folder.file("film.mkv")
        try await makeClip(film, size: "\(width)x\(height)", seconds: 0.2, video: ["-vf", "format=rgb24,lutrgb=40:190:200", "-c:v", "ffv1", "-pix_fmt", pixels], audio: nil, source: "color")
        let sent: [Double] = pixels == "gray" ? [] : [40, 190, 200]
        for format in [OutputFormat.jpeg, .webp, .png, .tiff] {
            let result = try await converter(folder, film, .moment(0), format, image: ImageSettings(quality: 100)).run(), picture = try Self.pixels(try pictures(result)[0])
            #expect(result.size == PixelSize(width, height) && picture.size == result.size)
            // The film itself is made in the usual, rougher way.
            let seen = picture.at(320, 180)
            #expect(zip(seen, sent).allSatisfy { abs($0 - $1) <= 5 }, "\(pixels) \(format): \(seen)")
        }
    }

    @Test func whatCannotBeIsSaid() async throws {
        let folder = try Folder(), film = folder.file("film.mp4"), size = PixelSize(320, 180)
        try await makeClip(film, size: "\(size.width)x\(size.height)", seconds: 1)
        await #expect(throws: ConversionFailure.noFrames) { try await converter(folder, film, .moment(5)).run() }
        await #expect(throws: ConversionFailure.noFrames) { try await converter(folder, film, .every, options: FileOptions(cut: TimeRangeCut(start: 3, end: 4))).run() }
        await #expect(throws: ConversionFailure.sourceMissing) { try await converter(folder, film, .every, onProgress: { _ in }).run(after: { try FileManager.default.removeItem(at: film) }) }
        #expect(folder.names.isEmpty)
    }

    @Test func argumentsOfOnesOwnCount() async throws {
        let folder = try Folder(), film = folder.file("film.mp4")
        try await makeClip(film, size: "320x180", seconds: 1, audio: nil)
        let result = try await converter(folder, film, .oneIn(10), arguments: "-vf hue=s=0").run()
        let pixel = try Self.pixels(result.file.appendingPathComponent("film-0002.png")).at(200, 40)
        #expect(result.pictureCount == 3 && pixel[0] == pixel[1] && pixel[1] == pixel[2])
        let one = try await converter(folder, film, .oneIn(10), arguments: "-update 1").run()
        #expect(one.pictureCount == 1)
    }

    /// So many that somebody has to agree first.
    @Test func thousandsAreOnlyWrittenWhenSomebodyAgreed() async throws {
        let folder = try Folder(), film = folder.file("long.mp4")
        try await makeClip(film, size: "64x64", rate: 60, seconds: 90, audio: nil)
        await #expect(throws: ConversionFailure.needsConfirmation(files: 5400, bytes: try await converter(folder, film, .every, .jpeg).estimatedFrames().bytes)) { try await converter(folder, film, .every, .jpeg).run() }
        #expect(folder.names == ["long.mp4"])
        let few = try await converter(folder, film, .perSecond(1), .jpeg).run()
        #expect(few.pictureCount == 90)
        let all = try await converter(folder, film, .every, .jpeg, isConfirmed: true).run(), names = try names(all)
        #expect(all.pictureCount == 5400 && names.count == 5400 && names.first == "long-0001.jpg" && names.last == "long-5400.jpg")
    }

    @Test func aDamagedFilmSaysWhereItBreaksOff() async throws {
        let folder = try Folder(), whole = folder.file("whole.mkv"), half = folder.file("half.mkv")
        try await makeClip(whole, seconds: 10)
        try Data(contentsOf: whole).prefix(Data(contentsOf: whole).count / 2).write(to: half)
        for mode in [FrameSettings.Mode.every, .perSecond(0.5)] {
            #expect(try await converter(folder, whole, mode, .jpeg).run().breaksOffAt == nil)
            let seconds = try #require(try await converter(folder, half, mode, .jpeg).run().breaksOffAt)
            #expect((3...7).contains(seconds))
        }
    }

    @Test func itSaysHowFarItIs() async throws {
        let folder = try Folder(), film = folder.file("film.mp4"), seen = Seen()
        try await makeClip(film, size: "1920x1080", seconds: 12, audio: nil)
        let converter = try await converter(folder, film, .every) { seen.add($0.fraction); if $0.expectedBytes != nil { seen.add(-1) } }
        _ = try await converter.run()
        #expect(seen.all.count >= 3 && seen.all == seen.all.sorted() && seen.all.allSatisfy { (0...1).contains($0) } && seen.all.last == 1, "\(seen.all)")
    }

    /// Stopped at any moment, also while paused: over within a second, and nothing is left.
    @Test func stoppingLeavesNothing() async throws {
        let folder = try Folder(), film = folder.file("film.mp4"), rounds = Self.runsOnCI ? 10 : 100
        try await makeClip(film, size: "1920x1080", seconds: 20, audio: nil)
        let original = try Data(contentsOf: film)
        var random = Seeded(state: 5), longest = 0.0, stopped = 0
        for round in 0..<rounds {
            // Some of them are still being tried out when they are stopped.
            let converter = try await converter(folder, film, .every, round % 2 == 0 ? .png : .jpeg, options: round % 4 == 1 ? FileOptions(cut: TimeRangeCut(start: 1, end: 19)) : FileOptions())
            let task = Task { try await converter.run() }
            try await Task.sleep(for: .milliseconds(Int.random(in: 0...600, using: &random)))
            if round % 5 == 0 { converter.pause() }
            let started = Date()
            task.cancel()
            do {
                try FileManager.default.removeItem(at: try await task.value.file)
            } catch ConversionFailure.cancelled { stopped += 1 }
            longest = max(longest, Date().timeIntervalSince(started))
            #expect(folder.names == ["film.mp4"], "\(folder.names)")
        }
        print("stopped \(stopped) of \(rounds) frames, at most \(String(format: "%.2f", longest)) s")
        #expect(stopped > rounds / 2 && (Self.runsOnCI || longest <= 1))
        #expect(try Data(contentsOf: film) == original)
    }
}

private extension Converter {
    func run(after change: () throws -> Void) async throws -> ConversionResult {
        try change()
        return try await run()
    }
}

/// On a small disk of another kind that `DISK` names, such as an exFAT disk image.
@Suite(.serialized, .enabled(if: tools.arePresent && ProcessInfo.processInfo.environment["DISK"] != nil))
struct FramesOnAnotherDiskTests {
    private func converter(_ folder: Folder, _ film: URL, _ disk: URL, _ mode: FrameSettings.Mode, _ format: OutputFormat, isConfirmed: Bool = false) async throws -> Converter {
        let settings = ConversionSettings(format: format, frames: FrameSettings(mode: mode))
        return Converter(ConversionRequest(source: film, info: try await tools.inspect(film), settings: settings, folder: disk, isConfirmed: isConfirmed), tools: tools, temporaryFiles: folder.temporaryFiles, onProgress: { _ in })
    }

    @Test func picturesGoThereAndAFullDiskIsLeftClean() async throws {
        let folder = try Folder(), film = folder.file("film.mov"), disk = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DISK"]!)
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: disk.path).filter { !$0.hasPrefix(".") || $0.contains("FormatChef") || $0.contains("formatchef") }.sorted() }
        try await makeClip(film, size: "1920x1080", seconds: 20, video: ["-vf", "noise=alls=40:allf=t", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-q:v", "70", "-pix_fmt", "yuv420p"], audio: nil)
        let before = try names()
        let first = try await converter(folder, film, disk, .perSecond(1), .jpeg).run(), second = try await converter(folder, film, disk, .perSecond(1), .jpeg).run()
        #expect(first.pictureCount == 20 && second.pictureCount == 20 && second.file.lastPathComponent == first.file.lastPathComponent + " 2" && first.file.deletingLastPathComponent().path == disk.path)
        for made in [first.file, second.file] { try FileManager.default.removeItem(at: made) }
        // Too much for the disk: said before anything is written.
        do {
            _ = try await converter(folder, film, disk, .every, .png).run()
            Issue.record("it had no room")
        } catch ConversionFailure.noRoom(let needed, let free) { print("DISK needed \(needed / 1_000_000) MB, free \(free / 1_000_000) MB") }
        #expect(try names() == before)
        // Nobody can say how many there will be: the disk runs full on the way.
        do {
            _ = try await converter(folder, film, disk, .scenes(0.0001), .png, isConfirmed: true).run()
            Issue.record("the disk was large enough")
        } catch { print("DISK full: \(error)") }
        #expect(try names() == before)
    }
}
