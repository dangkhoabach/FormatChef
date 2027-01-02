import AVFoundation
import Foundation
import Testing
@testable import FormatChefCore

/// Whole conversions with the bundled ffmpeg, on clips the tests draw themselves. One after the other: the Mac has one video encoder.
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct EndToEndTests {
    func convert(_ source: URL, _ settings: ConversionSettings, _ options: FileOptions = FileOptions(), folder: Folder, onProgress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }) async throws -> (result: ConversionResult, info: MediaInfo, log: Converter.Log) {
        let converter = Converter(ConversionRequest(source: source, info: try await tools.inspect(source), settings: settings, options: options),
                                  tools: tools, temporaryFiles: folder.temporaryFiles, onProgress: onProgress)
        let result = try await converter.run()
        return (result, try await tools.inspect(result.file), converter.currentLog)
    }

    /// What each preset has to come out as: container, codec of the picture, codec of the sound, short side.
    static let expected: [(String, String?, String?, Int?)] = [
        ("plays-everywhere", "h264", "aac", 360), ("smaller", "hevc", "aac", 360), ("smallest", "av1", "aac", 360), ("under-10-mb", "h264", "aac", 360),
        ("older-devices", "h264", "aac", 360), ("editing", "prores", "pcm_s16le", 360), ("web", "vp9", "opus", 360), ("container-only", "h264", "aac", 360),
        ("gif", "gif", nil, 270),
        ("mp3", nil, "mp3", nil), ("m4a", nil, "aac", nil), ("opus", nil, "opus", nil), ("flac", nil, "flac", nil), ("alac", nil, "alac", nil), ("wav", nil, "pcm_s16le", nil), ("aiff", nil, "pcm_s16be", nil),
        ("avi", "mpeg4", "mp3", 360), ("ts", "h264", "aac", 360), ("transparent-web", "vp9", "opus", 360),
        ("ogg", nil, "vorbis", nil), ("wavpack", nil, "wavpack", nil), ("ac3", nil, "ac3", nil), ("ringtone", nil, "aac", nil),
    ]

    @Test(arguments: expected)
    func everyPresetGivesWhatItSays(id: String, video: String?, audio: String?, shortSide: Int?) async throws {
        let folder = try Folder()
        let clip = folder.file("Clip thử.mkv")
        try await makeClip(clip)
        let preset = try #require(Preset.builtIn(id))
        let (result, info, _) = try await convert(clip, preset.settings, folder: folder)
        #expect(info.video?.codec == video && info.audio.first?.codec == audio && info.video?.size.shortSide == shortSide)
        #expect(result.file.lastPathComponent == "Clip thử.\(preset.settings.format.fileExtension)")
        // The last frame of a GIF lasts as long as the others, so it runs over by up to a frame.
        #expect(abs((info.duration ?? 0) - 2) < 0.1, "\(info.duration ?? 0)")
        #expect(folder.names.count == 2 && result.bytes > 0)
        if [.mp4, .mov, .m4a, .alac].contains(preset.settings.format) {
            let asset = AVURLAsset(url: result.file)
            #expect(try await asset.load(.isPlayable), "macOS itself can't play it")
        }
    }

    static let pairs = OutputFormat.formats(.video).flatMap { format in format.videoCodecs.filter { $0 != .copy }.map { (format, $0) } }

    @Test(arguments: pairs)
    func everyContainerHoldsEachOfItsCodecs(format: OutputFormat, codec: VideoCodec) async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mkv")
        try await makeClip(clip, seconds: 1, video: ["-c:v", "mpeg2video", "-b:v", "3M", "-pix_fmt", "yuv420p"])
        let (result, info, _) = try await convert(clip, ConversionSettings(format: format, video: VideoSettings(codec: codec)), folder: folder)
        #expect(info.video?.codec == CommandPlanner.ffmpegName(codec) && info.audio.count == 1)
        // AV1 plays only on the chips that decode it.
        if [.mp4, .mov].contains(format), ![.av1, .vp9].contains(codec) { #expect(try await AVURLAsset(url: result.file).load(.isPlayable)) }
    }

    @Test func anAnimatedWebPMoves() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4")
        try await makeClip(clip, seconds: 1)
        let converter = Converter(ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: Preset.builtIn("animated-webp")!.settings), tools: tools, temporaryFiles: folder.temporaryFiles)
        let result = try await converter.run()
        let picture = try #require(CGImageSourceCreateWithURL(result.file as CFURL, nil))
        #expect(CGImageSourceGetCount(picture) == 15)
    }

    /// Pictures that are all the same become one in a WebP, which is a result like any other.
    @Test(arguments: ["gif", "animated-webp"])
    func aFilmInWhichNothingMovesIsConvertedToo(id: String) async throws {
        let folder = try Folder()
        let clip = folder.file("still.mp4"), moving = folder.file("moving.mp4")
        try await makeClip(clip, source: "color")
        try await makeClip(moving, seconds: 1)
        for (source, options) in [(clip, FileOptions()), (moving, FileOptions(cut: TimeRangeCut(start: 0.5, end: 0.52)))] {
            let converter = Converter(ConversionRequest(source: source, info: try await tools.inspect(source), settings: Preset.builtIn(id)!.settings, options: options), tools: tools, temporaryFiles: folder.temporaryFiles)
            let result = try await converter.run()
            let picture = try #require(CGImageSourceCreateWithURL(result.file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            #expect(PixelSize(picture.width, picture.height) == result.size && result.bytes > 0)
        }
    }

    /// One plain red, coded with that matrix and labelled with it or not, comes out as that red: in the pictures the app shows and in moving pictures.
    @Test(arguments: [
        ("1920x1080", "bt709", true), ("1920x1080", "bt709", false), ("1920x1080", "smpte170m", true), ("640x360", "smpte170m", true), ("640x360", "smpte170m", false),
    ])
    func coloursStayTheSame(size: String, matrix: String, isLabelled: Bool) async throws {
        let folder = try Folder()
        let clip = folder.file("red.mp4"), other = folder.file("other.mp4")
        try await makeRed(clip, size: size, matrix: matrix, isLabelled: isLabelled)
        let info = try await tools.inspect(clip)
        #expect(info.video?.colorSpace == (isLabelled ? matrix : "unknown"))
        try expectRed(try #require(await tools.frames(of: clip, info: info, at: [0.5], height: 120).first).image, "preview")
        // Joined with a film of the other kind, whose colours have to stay too.
        try await makeRed(other, size: matrix == "bt709" ? "640x360" : "1280x534", matrix: matrix == "bt709" ? "smpte170m" : "bt709", isLabelled: false)
        let parts = [JoinedPart(source: clip, info: info), JoinedPart(source: other, info: try await tools.inspect(other))]
        for id in ["gif", "animated-webp"] {
            for joined in [[], parts] {
                let converter = Converter(ConversionRequest(source: clip, info: info, settings: Preset.builtIn(id)!.settings, options: FileOptions(joined: joined)), tools: tools, temporaryFiles: folder.temporaryFiles)
                let result = try await converter.run()
                let picture = try #require(CGImageSourceCreateWithURL(result.file as CFURL, nil))
                for frame in [0, CGImageSourceGetCount(picture) - 1] {
                    try expectRed(try #require(CGImageSourceCreateImageAtIndex(picture, frame, nil)), "\(id) \(joined.count) \(frame)")
                }
            }
        }
    }

    func makeRed(_ file: URL, size: String, matrix: String, isLabelled: Bool) async throws {
        let label = isLabelled ? "colorspace=\(matrix):color_primaries=\(matrix):color_trc=bt709" : "colorspace=unknown:color_primaries=unknown:color_trc=unknown"
        // Something moves at the top, or WebP would keep a single picture.
        let exit = try await ToolProcess(tools.ffmpeg, arguments: [
            "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "color=0xc93c27:size=\(size):rate=10:duration=1,format=gbrp[red];testsrc2=size=160x90:rate=10:duration=1,format=gbrp[top];[red][top]overlay=format=gbrp",
            "-vf", "scale=out_color_matrix=\(matrix):out_range=tv:flags=accurate_rnd,format=yuv420p,setparams=\(label)", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "4M", file.path,
        ]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
    }

    func expectRed(_ image: CGImage, _ what: String) throws {
        let middle = try #require(image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(middle, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        // The wrong matrix is off by 12 to 14 in red and green.
        #expect(zip(pixel, [0xc9, 0x3c, 0x27]).allSatisfy { abs(Int($0) - $1) <= 5 }, "\(what): \(pixel.prefix(3))")
    }

    @Test(arguments: [("mpeg2video", "mpg"), ("mpeg4", "avi"), ("wmv2", "wmv"), ("flv1", "flv"), ("libvpx", "webm"), ("libsvtav1", "mkv")])
    func whatMacOSCannotOpenIsReadToo(codec: String, fileExtension: String) async throws {
        let folder = try Folder()
        let clip = folder.file("old.\(fileExtension)")
        try await makeClip(clip, video: ["-c:v", codec, "-b:v", "1M", "-pix_fmt", "yuv420p"], audio: ["-c:a", fileExtension == "webm" ? "libopus" : "mp3"] + (fileExtension == "flv" ? ["-ar", "44100"] : []))
        let (_, info, _) = try await convert(clip, Preset.builtIn("plays-everywhere")!.settings, folder: folder)
        #expect(info.video?.codec == "h264" && info.audio.first?.codec == "aac")
        #expect(abs((info.duration ?? 0) - 2) < 0.15)
    }

    @Test func aFileUnderASizeStaysUnderItWithASmallerPicture() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mov")
        // Noise is the hardest thing there is to encode.
        try await makeClip(clip, size: "1280x720", seconds: 6, video: ["-vf", "noise=alls=60:allf=t", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "40M", "-pix_fmt", "yuv420p"])
        for codec in [VideoCodec.h264, .hevc, .av1] {
            let target: Int64 = 700_000
            let settings = ConversionSettings(format: .mp4, video: VideoSettings(codec: codec, rate: .targetSize(target)), audio: AudioSettings(bitRate: 128))
            let (result, info, _) = try await convert(clip, settings, folder: folder)
            #expect(result.bytes <= target, "\(codec) \(result.bytes)")
            #expect(try #require(info.video).size.shortSide < 720 || codec == .av1, "\(codec)")
        }
        let impossible = ConversionSettings(format: .mp4, video: VideoSettings(codec: .h264, rate: .targetSize(20_000)))
        await #expect(throws: ConversionFailure.cannotReachSize(bytes: 20_000)) { try await self.convert(clip, impossible, folder: folder) }
        #expect(!folder.names.contains { $0.hasPrefix(".") })
    }

    @Test func cutsLandWhereTheyShould() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4")
        try await makeClip(clip, seconds: 8, extra: ["-g", "60"])
        let source = try await tools.inspect(clip)
        let key = try await tools.keyFrame(before: 5.3, in: clip, info: source)
        #expect(abs(key - 4) < 0.05)
        #expect(try await tools.keyFrame(before: 0, in: clip, info: source) == 0)

        let settings = Preset.builtIn("plays-everywhere")!.settings
        let fast = try await convert(clip, settings, FileOptions(cut: TimeRangeCut(start: key, end: 7, mode: .fast)), folder: folder)
        #expect(abs((fast.info.duration ?? 0) - (7 - key)) < 0.1, "\(fast.info.duration ?? 0)")
        #expect(fast.log.commands.first?.contains("-c:v copy") == true)
        let exact = try await convert(clip, settings, FileOptions(cut: TimeRangeCut(start: 5.3, end: 6.8)), folder: folder)
        #expect(abs((exact.info.duration ?? 0) - 1.5) < 1.0 / 30 + 0.01, "\(exact.info.duration ?? 0)")
        #expect(exact.log.commands.count == 1 && exact.log.lines.first?.hasPrefix("Input #0") == true, "\(exact.log.lines.prefix(3))")
    }

    @Test func replacedSoundIsAsLongAsThePicture() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4"), song = folder.file("song.mp3")
        try await makeClip(clip)
        try await makeTone(song, seconds: 5)
        let (_, info, _) = try await convert(clip, Preset.builtIn("plays-everywhere")!.settings, FileOptions(audio: .replace(song)), folder: folder)
        #expect(info.audio.count == 1 && abs((info.duration ?? 0) - 2) < 0.1)
        let silent = try await convert(clip, Preset.builtIn("plays-everywhere")!.settings, FileOptions(audio: .none), folder: folder)
        #expect(silent.info.audio.isEmpty)
    }

    @Test func subtitlesBecomeATrackOrPartOfThePicture() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4"), subtitles = folder.file("it's, phụ đề [vi].srt")
        try await makeClip(clip)
        try "1\n00:00:00,100 --> 00:00:01,900\nXin chào Việt Nam\n".write(to: subtitles, atomically: true, encoding: .utf8)
        for format in [OutputFormat.mp4, .mkv, .webm] {
            var settings = Preset.builtIn(format == .webm ? "web" : "plays-everywhere")!.settings
            settings.setFormat(format)
            let (_, info, _) = try await convert(clip, settings, FileOptions(subtitles: SubtitleChoice(file: subtitles, language: "vie")), folder: folder)
            #expect(info.subtitles.count == 1 && info.subtitles.first?.language == "vie", "\(format)")
        }
        let plain = try await convert(clip, ConversionSettings(format: .mp4, video: VideoSettings(codec: .h264)), folder: folder)
        let burned = try await convert(clip, ConversionSettings(format: .mp4, video: VideoSettings(codec: .h264)), FileOptions(subtitles: SubtitleChoice(file: subtitles, mode: .burned(SubtitleStyle()))), folder: folder)
        #expect(burned.info.subtitles.isEmpty)
        let before = try #require(await tools.frames(of: plain.result.file, info: plain.info, at: [1], height: 360).first).image
        let after = try #require(await tools.frames(of: burned.result.file, info: burned.info, at: [1], height: 360).first).image
        #expect(before.dataProvider?.data != after.dataProvider?.data)
    }

    @Test func progressArrivesAndEndsAtOne() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4")
        try await makeClip(clip, size: "1920x1080", seconds: 10)
        let seen = Seen()
        _ = try await convert(clip, Preset.builtIn("smaller")!.settings, folder: folder) { seen.add($0.fraction) }
        #expect(seen.all.count >= 2 && seen.all == seen.all.sorted() && seen.all.last == 1)
    }

    @Test func cancellingLeavesNothingEvenWhilePaused() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4")
        try await makeClip(clip, size: "1920x1080", seconds: 20)
        let info = try await tools.inspect(clip)
        for round in 0..<20 {
            let converter = Converter(ConversionRequest(source: clip, info: info, settings: Preset.builtIn("smallest")!.settings), tools: tools, temporaryFiles: folder.temporaryFiles)
            let task = Task { try await converter.run() }
            try await Task.sleep(for: .milliseconds(round * 15))
            if round % 2 == 0 { converter.pause() }
            task.cancel()
            await #expect(throws: ConversionFailure.cancelled) { try await task.value }
        }
        #expect(folder.names == ["clip.mp4"])
    }

    @Test func aPausedConversionGoesOnWhereItStopped() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mp4")
        try await makeClip(clip, size: "1920x1080", seconds: 10)
        let converter = Converter(ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: Preset.builtIn("smaller")!.settings), tools: tools, temporaryFiles: folder.temporaryFiles)
        let task = Task { try await converter.run() }
        try await Task.sleep(for: .milliseconds(400))
        converter.pause()
        try await Task.sleep(for: .seconds(2))
        converter.resume()
        let result = try await task.value
        #expect(result.seconds > 2)
        #expect(abs((try await tools.inspect(result.file).duration ?? 0) - 10) < 0.1)
    }

    @Test func theReasonIsNotWhatComesAfterIt() {
        let lines = [
            "Stream mapping:", "  Stream #0:0 -> #0:0 (h264 (native) -> hevc (hevc_videotoolbox))", "[hevc_videotoolbox @ 0x1] Error encoding frame: -12903",
            "[vost#0:0/hevc_videotoolbox @ 0x2] Task finished with error: Generic error in an external library", "[vost#0:0/hevc_videotoolbox @ 0x2] Terminating thread with error: Generic error in an external library",
            "[mp4 @ 0x5] Starting second pass: moving the moov atom to the beginning of the file", "[out#0/mp4 @ 0x3] video:625KiB audio:35KiB subtitle:0KiB other streams:0KiB global headers:0KiB muxing overhead: 0.450256%", "frame=   90 fps= 30 q=-0.0 Lsize=     663KiB", "[aac @ 0x4] Qavg: 116.8", "Conversion failed!",
        ]
        #expect(ConversionFailure.from(errorLines: lines, status: 187) == .encoder(message: "[hevc_videotoolbox @ 0x1] Error encoding frame: -12903"))
        // A crash.
        #expect(ConversionFailure.from(errorLines: ["Stream mapping:", "frame=   90"], status: 11) == .encoder(message: "Stream mapping: (11)"))
        #expect(ConversionFailure.from(errorLines: [], status: 9) == .encoder(message: "(9)"))
    }

    @Test func brokenFilesFailWithAReason() async throws {
        let folder = try Folder()
        let noise = folder.file("noise.mp4"), text = folder.file("notes.txt"), empty = folder.file("empty.mkv"), list = folder.file("list.m3u8")
        try Data((0..<50_000).map { _ in UInt8.random(in: 0...255) }).write(to: noise)
        try Data("just some words\n".utf8).write(to: text)
        try Data().write(to: empty)
        try Data("#EXTM3U\nhttp://example.com/a.ts\n".utf8).write(to: list)
        for file in [text, empty] { await #expect(throws: ConversionFailure.unreadable) { try await tools.inspect(file) } }
        await #expect(throws: ConversionFailure.self) { try await tools.inspect(noise) }
        await #expect(throws: ConversionFailure.pointsAtOtherFiles) { try await tools.inspect(list) }
        await #expect(throws: ConversionFailure.sourceMissing) { try await tools.inspect(folder.file("gone.mp4")) }

        let clip = folder.file("clip.mp4")
        try await makeClip(clip)
        let locked = folder.file("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o555])
        let request = ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: Preset.builtIn("mp3")!.settings, folder: locked)
        await #expect(throws: ConversionFailure.cannotWrite(folder: locked.path)) { try await Converter(request, tools: tools, temporaryFiles: folder.temporaryFiles).run() }
    }

    @Test func aDamagedFileSaysWhereItBreaksOff() async throws {
        let folder = try Folder()
        let whole = folder.file("whole.mkv"), half = folder.file("half.mkv")
        try await makeClip(whole, seconds: 10)
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count / 2).write(to: half)
        let settings = Preset.builtIn("older-devices")!.settings
        for (file, isDamaged) in [(whole, false), (half, true)] {
            let request = ConversionRequest(source: file, info: try await tools.inspect(file), settings: settings)
            let result = try await Converter(request, tools: tools, temporaryFiles: folder.temporaryFiles).run()
            #expect((result.breaksOffAt != nil) == isDamaged)
            if let seconds = result.breaksOffAt { #expect((3...7).contains(seconds)) }
        }
    }

    @Test(arguments: ["JPEG", "PNG", "HEIC"])
    func aDamagedPictureSaysSo(format: String) async throws {
        let folder = try Folder()
        let drawn = folder.file("drawn.png"), whole = folder.file("whole 50%d." + format.lowercased())
        try #require(try await ToolProcess(tools.ffmpeg, arguments: ["-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1920x1080", "-frames:v", "1", "-f", "image2", "-update", "1", drawn.path]).run().succeeded)
        try ImageConverter.convert(drawn, to: whole, format: try #require(OutputFormat.formats(.image).first { $0.fileExtension == whole.pathExtension || $0.fileExtension == "jpg" && format == "JPEG" }), settings: ImageSettings())
        let data = try Data(contentsOf: whole)
        let short = folder.file("short." + whole.pathExtension), overwritten = folder.file("overwritten." + whole.pathExtension)
        try data.dropLast(data.count / 20).write(to: short)
        try (data.prefix(data.count / 2) + Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 167 &+ $0 >> 5) }) + data.dropFirst(data.count / 2 + 4096)).write(to: overwritten)
        for (file, isDamaged) in [(whole, false), (short, true), (overwritten, true)] {
            for preset in ["tiff", "webp"] {
                let converted = { try await convert(file, Preset.builtIn(preset)!.settings, folder: folder).result.originalIsDamaged }
                if isDamaged, format == "HEIC" {
                    // Nothing of it can be read.
                    await #expect(throws: ConversionFailure.unreadable, "\(file.lastPathComponent), \(preset)") { try await converted() }
                } else {
                    #expect(try await converted() == isDamaged, "\(file.lastPathComponent), \(preset)")
                }
            }
        }
    }

    @Test func aPictureBrokenOffIsNoFilm() async throws {
        let folder = try Folder()
        let whole = folder.file("whole.jpg"), half = folder.file("half.jpg")
        let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1920x1080", "-frames:v", "1", "-c:v", "mjpeg", "-pix_fmt", "yuvj420p", "-f", "image2", "-update", "1", whole.path]).run()
        try #require(exit.succeeded)
        try Data(contentsOf: whole).prefix(20_000).write(to: half)
        #expect(try await tools.inspect(whole).kind == .image)
        do { #expect(try await tools.inspect(half).kind == .image) } catch { #expect(error as? ConversionFailure == .unreadable) }
    }

    @Test func theEstimateIsNearTheResult() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mov")
        try await makeClip(clip, size: "1280x720", seconds: 20)
        for id in ["smaller", "mp3", "wav"] {
            let settings = Preset.builtIn(id)!.settings
            let converter = Converter(ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: settings), tools: tools, temporaryFiles: folder.temporaryFiles)
            let estimate = try #require(await converter.estimatedBytes())
            let bytes = try await converter.run().bytes
            #expect(abs(Double(estimate) / Double(bytes) - 1) < 0.25, "\(id): \(estimate) for \(bytes)")
        }
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ value: Double) { lock.withLock { values.append(value) } }
    var all: [Double] { lock.withLock { values } }
}
