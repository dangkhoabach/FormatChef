import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// Films made of pictures with the bundled ffmpeg.
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct SequenceConvertTests {
    private static let runsOnCI = ProcessInfo.processInfo.environment["CI"] != nil

    private func film(_ codec: VideoCodec = .h264, format: OutputFormat = .mov, maxShortSide: Int? = nil, keepsTransparency: Bool? = nil) -> ConversionSettings {
        ConversionSettings(format: format, video: VideoSettings(codec: codec, maxShortSide: maxShortSide, keepsTransparency: keepsTransparency))
    }

    private func names(_ folder: Folder) -> [String] { folder.names.filter { $0 != "Pictures" } }

    /// Every kind macOS or the app itself writes, by its extension.
    private static func encoded(_ image: CGImage, _ kind: String, orientation: Int = 1) throws -> Data {
        switch kind {
        case "webp": try #require(WebPEncoder.encode(image, quality: 90))
        case "progressive.jpg": try Drawn.data(image, orientation: orientation, isProgressive: true)
        default: try Drawn.data(image, try #require(UTType(filenameExtension: kind)).identifier, orientation: orientation)
        }
    }

    // MARK: - As many frames as pictures, in their order

    /// Folders as they come: other names, numbers left out, mixed kinds, sizes and turns.
    @Test func everyPictureIsInTheFilmOnceAndInItsPlace() async throws {
        let count = Self.runsOnCI ? 40 : 200
        let kinds = ["jpg", "progressive.jpg", "png", "heic", "tiff", "webp"]
        // A few at a time: the films are tiny.
        try await withThrowingTaskGroup(of: Void.self) { group in
            func add(_ seed: Int) {
                group.addTask {
                    var random = Seeded(state: UInt64(seed))
                    let folder = try Folder(), length = Int.random(in: 1...20, using: &random), isMixed = Bool.random(using: &random)
                    let sizes = [PixelSize(320, 240), PixelSize(240, 320), PixelSize(400, 400), PixelSize(301, 203), PixelSize(640, 360)]
                    let kind = kinds.randomElement(using: &random)!, size = sizes.randomElement(using: &random)!, stem = ["IMG_", "Ảnh 50% ", "", "a.b-"].randomElement(using: &random)!
                    var number = Int.random(in: 0...20, using: &random), wanted: [Int] = []
                    for _ in 0..<length {
                        number += Int.random(in: 0..<10, using: &random) == 0 ? 3 : 1
                        let mark = Int.random(in: 0..<64, using: &random)
                        let picture = isMixed ? sizes.randomElement(using: &random)! : size, kind = isMixed ? kinds.randomElement(using: &random)! : kind
                        let orientation = kind.hasSuffix("jpg") || kind == "tiff" ? [1, 1, 3, 6, 8].randomElement(using: &random)! : 1
                        try folder.write(try Self.encoded(Drawn.numbered(mark, picture, orientation: orientation), kind, orientation: orientation), "Pictures/\(stem)\(number).\(kind)")
                        wanted.append(mark)
                    }
                    var sequence = SequenceSettings()
                    sequence.fillsFrame = Bool.random(using: &random)
                    sequence.speed = .picturesPerSecond([24, 30, 60].randomElement(using: &random)!)
                    let codec = [VideoCodec.h264, .hevc, .proRes].randomElement(using: &random)!
                    let film = try await Film.make(folder, ConversionSettings(format: .mov, video: VideoSettings(codec: codec)), sequence)
                    let found = try await Film.numbers(film.result.file, try #require(film.result.size))
                    #expect(found == wanted, "\(seed): \(codec) \(kind) \(isMixed) \(film.result.size!) \(found) instead of \(wanted)")
                }
            }
            for seed in 0..<min(4, count) { add(seed) }
            var next = 4
            while try await group.next() != nil { if next < count { add(next); next += 1 } }
        }
    }

    /// Everything macOS reads, one after the other in one film.
    @Test func everyKindOfPictureInOneFilm() async throws {
        let folder = try Folder(), size = PixelSize(320, 240)
        var kinds = ["jpg", "progressive.jpg", "png", "heic", "tiff", "webp", "bmp", "gif", "jp2", "exr", "psd"]
        for (number, kind) in kinds.enumerated() { try folder.write(try Self.encoded(Drawn.numbered(number + 8, size), kind), "Pictures/\(number + 10).\(kind)") }
        // Written by the app itself, since macOS can't or won't everywhere.
        for (kind, format) in [("jxl", OutputFormat.jxl), ("avif", .avif)] {
            let source = folder.file("one.png")
            try folder.write(try Drawn.data(Drawn.numbered(kinds.count + 8, size), UTType.png.identifier), "one.png")
            let result = try await Converter(ConversionRequest(source: source, info: try await tools.inspect(source), settings: ConversionSettings(format: format, image: ImageSettings(quality: 95))), tools: tools, temporaryFiles: folder.temporaryFiles).run()
            try FileManager.default.moveItem(at: result.file, to: folder.file("Pictures/\(kinds.count + 10).\(kind)"))
            try FileManager.default.removeItem(at: source)
            kinds.append(kind)
        }
        for settings in [film(.hevc), film(.proRes)] {
            let film = try await Film.make(folder, settings)
            #expect(try await Film.numbers(film.result.file, size) == Array(8..<(8 + kinds.count)))
        }
    }

    @Test func aFewPicturesASecondStandStill() async throws {
        let folder = try Folder(), size = PixelSize(320, 240)
        for number in 0..<7 { try folder.write(try Drawn.data(Drawn.numbered(number, size)), "Pictures/\(number).jpg") }
        for (rate, held) in [(0.5, 60), (3, 10), (12, 0), (7, 0)] as [(Double, Int)] {
            var sequence = SequenceSettings()
            sequence.speed = .picturesPerSecond(rate)
            let film = try await Film.make(folder, film(), sequence), found = try await Film.numbers(film.result.file, size)
            #expect(abs(Double(found.count) - 7 * 30 / rate) <= 1, "\(rate): \(found.count)")
            if held > 0 { #expect(found == (0..<7).flatMap { Array(repeating: $0, count: held) }) } else { #expect(Array(Set(found)).sorted() == Array(0..<7) && found == found.sorted()) }
            let info = try await tools.inspect(film.result.file)
            #expect(abs((info.duration ?? 0) - 7 / rate) < 0.05 && info.video?.frameRate == 30)
        }
    }

    @Test(arguments: [("mp4", VideoCodec.av1), ("webm", .vp9), ("mkv", .h264)])
    func otherContainersAndCodecs(format: String, codec: VideoCodec) async throws {
        let folder = try Folder(), size = PixelSize(320, 240)
        for number in 0..<30 { try folder.write(try Drawn.data(Drawn.numbered(number, size)), "Pictures/\(number).jpg") }
        let film = try await Film.make(folder, film(codec, format: OutputFormat(rawValue: format)!))
        #expect(try await Film.numbers(film.result.file, size) == Array(0..<30) && film.result.file.lastPathComponent == "Pictures.\(format)")
    }

    // MARK: - Sound and brightness

    @Test func aSoundIsCutToTheLengthOfTheFilm() async throws {
        let folder = try Folder(), song = folder.file("song.m4a"), short = folder.file("short.wav")
        for number in 0..<45 { try folder.write(try Drawn.data(Drawn.numbered(number, PixelSize(320, 240))), "Pictures/\(number).jpg") }
        try await makeTone(song, seconds: 6)
        try await makeTone(short, seconds: 0.5)
        for (sound, preset) in [(song, "plays-everywhere"), (song, "editing"), (short, "smaller")] {
            var settings = Preset.builtIn(preset)!.settings
            if sound == short { settings.audio.loudness = -16 }
            let film = try await Film.make(folder, settings, options: FileOptions(audio: .replace(sound))), info = try await tools.inspect(film.result.file)
            #expect(info.audio.count == 1 && abs((info.duration ?? 0) - 1.5) < 0.05 && info.video?.frameRate == 30, "\(preset) \(info.duration ?? 0)")
            #expect(try await Film.numbers(film.result.file, PixelSize(320, 240)) == Array(0..<45))
        }
    }

    /// Every other picture a little darker, as a camera's own exposure does it.
    @Test(arguments: [("mov", VideoCodec.h264, false), ("mov", .proRes, false), ("mov", .proRes, true)])
    func brightnessIsEvenedOut(format: String, codec: VideoCodec, keepsTransparency: Bool) async throws {
        let folder = try Folder(), size = PixelSize(320, 240)
        for number in 0..<24 {
            let grey = CGFloat(number % 2 == 0 ? 120 : 140) / 255
            let image = Drawn.image(size) { $0.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 320, height: 240)) }
            try folder.write(try Drawn.data(image), "Pictures/\(number).jpg")
        }
        func jump(_ smooths: Bool) async throws -> Int {
            var sequence = SequenceSettings()
            sequence.smoothsBrightness = smooths
            let film = try await Film.make(folder, film(codec, format: OutputFormat(rawValue: format)!, keepsTransparency: keepsTransparency), sequence)
            let luma = [UInt8](try await Film.pixels(film.result.file, "gray", filters: "extractplanes=y")), middle = stride(from: size.pixels / 2, to: luma.count, by: size.pixels).map { Int(luma[$0]) }
            #expect(middle.count == 24)
            return zip(middle, middle.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        }
        let (before, after) = (try await jump(false), try await jump(true))
        #expect(before >= 15 && after <= 3, "\(before) \(after)")
    }

    // MARK: - What is see-through

    @Test func transparencyIsKept() async throws {
        let folder = try Folder(), size = PixelSize(200, 100)
        // Red, half of it see-through, moving over nothing.
        for number in 0..<6 {
            let image = Drawn.image(size, isTransparent: true) { context in
                context.setFillColor(CGColor(srgbRed: 200.0 / 255, green: 40.0 / 255, blue: 40.0 / 255, alpha: 1))
                context.fill(CGRect(x: number * 20, y: 0, width: 40, height: 100))
                context.setFillColor(CGColor(srgbRed: 200.0 / 255, green: 40.0 / 255, blue: 40.0 / 255, alpha: 0.5))
                context.fill(CGRect(x: number * 20 + 40, y: 0, width: 40, height: 100))
            }
            try folder.write(try Drawn.data(image, UTType.png.identifier), "Pictures/\(number).png")
        }
        func isNear(_ one: [Int], _ other: [Int], _ most: Int) -> Bool { zip(one, other).allSatisfy { abs($0 - $1) <= most } }
        /// Red, green, blue and transparency of a picture at a place.
        func color(_ image: CGImage, _ x: Int) -> [Int] {
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Drawn.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: -x, y: -50, width: size.width, height: size.height))
            let alpha = Int(pixel[3])
            return (alpha == 0 ? [0, 0, 0] : pixel.prefix(3).map { Int($0) * 255 / alpha }) + [alpha]
        }
        for format in [OutputFormat.gif, .animatedWebP, .apng] {
            let film = try await Film.make(folder, ConversionSettings(format: format)), source = try #require(CGImageSourceCreateWithURL(film.result.file as CFURL, nil))
            #expect(CGImageSourceGetCount(source) == 6 && film.result.file.lastPathComponent == "Pictures.\(format.fileExtension)")
            for number in 0..<6 {
                let image = try #require(CGImageSourceCreateImageAtIndex(source, number, nil)), start = number * 20
                #expect(isNear(color(image, start + 20), [200, 40, 40, 255], format == .apng ? 0 : 8), "\(format) \(number): \(color(image, start + 20))")
                // GIF has pixels that are there and pixels that aren't, nothing in between.
                #expect(format == .gif || isNear(color(image, start + 60), [200, 40, 40, 128], format == .apng ? 2 : 8), "\(format) \(number): \(color(image, start + 60))")
                // What the picture before had there is gone.
                #expect(color(image, start + 95)[3] == 0 && (number == 0 || color(image, start - 10)[3] == 0), "\(format) \(number)")
            }
        }
        let film = try await Film.make(folder, film(.proRes, keepsTransparency: true)), data = try await Film.pixels(film.result.file, "yuva444p10le")
        let info = try await tools.inspect(film.result.file)
        #expect(info.video?.pixelFormat.hasPrefix("yuva444p") == true && data.count == size.pixels * 4 * 2 * 6)
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
        func pixel(_ x: Int, frame: Int) -> [Int] {
            let start = frame * size.pixels * 4 + 50 * size.width + x, planes = (0..<4).map { Double(values[start + $0 * size.pixels]) }
            return YCbCr.toRGB(planes[0], planes[1], planes[2], scale: 4).map { Int($0.rounded()) } + [Int((planes[3] / 1023 * 255).rounded())]
        }
        #expect(isNear(pixel(20, frame: 0), [200, 40, 40, 255], 3) && isNear(pixel(60, frame: 0), [200, 40, 40, 128], 4) && pixel(150, frame: 0)[3] <= 1, "\(pixel(20, frame: 0)) \(pixel(60, frame: 0)) \(pixel(150, frame: 0))")

        // That film once more, by the presets that promise it.
        func again(_ id: String) async throws -> ConversionResult {
            try await Converter(ConversionRequest(source: film.result.file, info: info, settings: Preset.builtIn(id)!.settings), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        }
        let copy = try await Film.pixels(try await again("transparent").file, "yuva444p10le"), copied = copy.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
        #expect(copied.count == values.count && zip(copied, values).allSatisfy { abs(Int($0) - Int($1)) <= 24 }, "\(zip(copied, values).map { abs(Int($0) - Int($1)) }.max() ?? 0)")
        let moving = try #require(CGImageSourceCreateWithURL(try await again("apng").file as CFURL, nil)), first = try #require(CGImageSourceCreateImageAtIndex(moving, 0, nil))
        #expect(isNear(color(first, 20), [200, 40, 40, 255], 4) && isNear(color(first, 60), [200, 40, 40, 128], 5) && color(first, 150)[3] <= 1, "\(color(first, 20)) \(color(first, 60)) \(color(first, 150))")
    }

    @Test func aFilmAsMovingPNG() async throws {
        let folder = try Folder(), clip = folder.file("clip.mp4")
        try await makeClip(clip, size: "640x360", seconds: 1)
        let result = try await Converter(ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: ConversionSettings(format: .apng)), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        let source = try #require(CGImageSourceCreateWithURL(result.file as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 12 && result.file.pathExtension == "png" && result.size == PixelSize(480, 270))
    }

    // MARK: - When it goes wrong, and the originals

    /// One after the other at the same folder: whatever happens, the pictures are as they were, and nothing is left beside them.
    @Test func theOriginalsStayAsTheyWere() async throws {
        let folder = try Folder(), size = PixelSize(1600, 1200)
        let photos = try (0..<4).map { try Drawn.data(Drawn.photo($0, size)) }
        for number in 0..<40 { try folder.write(photos[number % 4], "Pictures/\(number).jpg") }
        try folder.write(try Drawn.data(Drawn.photo(9, size), UTType.heic.identifier), "Pictures/40.heic")
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.file("Pictures").path) {
            let path = folder.file("Pictures/\(name)").path
            #expect(setxattr(path, "com.example.note", "mine", 4, 0, 0) == 0)
            try FileManager.default.setAttributes([.modificationDate: old, .posixPermissions: 0o444], ofItemAtPath: path)
        }
        var before = try Fingerprint(folder.file("Pictures"))
        #expect(before.files.count == 41)

        let film = try await Film.make(folder, film(.hevc))
        #expect(names(folder) == ["Pictures.mov"] && film.result.bytes > 0)
        #expect(try Fingerprint(folder.file("Pictures")) == before)
        try FileManager.default.removeItem(at: film.result.file)

        // Stopped somewhere on the way.
        let converter = try await Film.converter(folder, self.film(.hevc))
        let task = Task { try await converter.run() }
        try await Task.sleep(for: .milliseconds(250))
        task.cancel()
        await #expect(throws: ConversionFailure.cancelled) { try await task.value }
        #expect(names(folder).isEmpty)
        #expect(try Fingerprint(folder.file("Pictures")) == before)

        // One of them is damaged: it is named, and there is no film.
        try folder.write(photos[0].prefix(photos[0].count / 2), "Pictures/20a.jpg")
        before = try Fingerprint(folder.file("Pictures"))
        await #expect(throws: ConversionFailure.picture(name: "20a.jpg")) { try await Film.make(folder, self.film(.hevc)) }
        #expect(names(folder).isEmpty)
        #expect(try Fingerprint(folder.file("Pictures")) == before)
    }

    @Test func whatIsMissingIsSaid() async throws {
        let folder = try Folder()
        for number in 0..<5 { try folder.write(try Drawn.data(Drawn.numbered(number, PixelSize(320, 240))), "Pictures/\(number).jpg") }
        let gone = try await Film.converter(folder, film())
        try FileManager.default.removeItem(at: folder.file("Pictures/3.jpg"))
        await #expect(throws: ConversionFailure.picture(name: "3.jpg")) { try await gone.run() }
        let all = try await Film.converter(folder, film())
        try FileManager.default.removeItem(at: folder.file("Pictures"))
        await #expect(throws: ConversionFailure.sourceMissing) { try await all.run() }
        #expect(names(folder).isEmpty)
    }

    /// ffmpeg gives up while pictures are still coming: its reason is told, not that nobody took them.
    @Test func whatFFmpegSaysIsTold() async throws {
        let folder = try Folder(), photo = try Drawn.data(Drawn.photo(1, PixelSize(1600, 1200)))
        for number in 0..<60 { try folder.write(photo, "Pictures/\(number).jpg") }
        var settings = film()
        settings.ffmpegArguments = "-vf scale=no:such"
        do {
            _ = try await Film.make(folder, settings)
            Issue.record("it can't succeed")
        } catch ConversionFailure.encoder(let message) {
            #expect(!message.isEmpty)
        }
        #expect(names(folder).isEmpty)
        // It goes wrong before ffmpeg is there to take any pictures.
        var options = FileOptions()
        options.subtitles = SubtitleChoice(file: folder.file("gone.srt"), mode: .burned(SubtitleStyle()))
        await #expect(throws: (any Error).self) { try await Film.make(folder, self.film(), options: options) }
        #expect(names(folder).isEmpty)
        // Its own filters work on the film as on any other.
        settings.ffmpegArguments = "-vf hflip,fps=15"
        let film = try await Film.make(folder, settings)
        #expect(try await tools.frameCount(of: film.result.file) == 30)
    }

    @Test func thereIsNoTellingTheSizeBefore() async throws {
        let folder = try Folder()
        for number in 0..<30 { try folder.write(try Drawn.data(Drawn.numbered(number, PixelSize(320, 240))), "Pictures/\(number).jpg") }
        #expect(try await Film.converter(folder, film()).estimatedBytes() == nil)
        let rated = ConversionSettings(format: .mp4, video: VideoSettings(codec: .h264, rate: .bitRate(8000)))
        #expect(try await Film.converter(folder, rated).estimatedBytes() == 1_000_000)
    }

    @Test(arguments: [OutputFormat.mov, .gif, .animatedWebP])
    func itSaysHowFarItIs(format: OutputFormat) async throws {
        let folder = try Folder(), seen = Seen()
        let photos = try (0..<4).map { try Drawn.data(Drawn.photo($0, PixelSize(1600, 1200))) }
        for number in 0..<240 { try folder.write(photos[number % 4], "Pictures/\(number).jpg") }
        let settings = ConversionSettings(format: format, video: VideoSettings(codec: .hevc))
        let converter = try await Film.converter(folder, settings) { seen.add($0.fraction); if $0.expectedBytes == 0 { seen.add(-1) } }
        _ = try await converter.run()
        #expect(seen.all.count >= 2 && seen.all == seen.all.sorted() && seen.all.allSatisfy { (0...1).contains($0) }, "\(seen.all)")
    }

    /// A film that is paused gets no more pictures, and has all of them in the end.
    @Test func aPauseLosesNothing() async throws {
        let folder = try Folder(), seen = Seen(), photos = try (0..<4).map { try Drawn.data(Drawn.photo($0, PixelSize(2000, 1500))) }
        for number in 0..<400 { try folder.write(photos[number % 4], "Pictures/\(number).jpg") }
        let converter = try await Film.converter(folder, film(.hevc)) { seen.add($0.fraction) }
        let task = Task { try await converter.run() }
        while seen.all.allSatisfy({ $0 == 0 }), !task.isCancelled { try await Task.sleep(for: .milliseconds(10)) }
        converter.pause()
        // The few that ffmpeg has already are still encoded, which takes a moment without a chip for it.
        var atPause = -1.0
        while seen.all.last != atPause {
            atPause = seen.all.last ?? 1
            try await Task.sleep(for: .seconds(2))
        }
        #expect(atPause < 0.25)
        converter.resume()
        #expect(try await tools.frameCount(of: try await task.value.file) == 400)
    }

    /// Stopped at any moment, also while paused: over within a second, and nothing is left.
    @Test func stoppingLeavesNothing() async throws {
        let folder = try Folder(), photos = try (0..<4).map { try Drawn.data(Drawn.photo($0, PixelSize(4000, 3000))) }, rounds = Self.runsOnCI ? 10 : 100
        for number in 0..<60 { try folder.write(photos[number % 4], "Pictures/\(number).jpg") }
        try folder.write(try Drawn.data(Drawn.photo(9, PixelSize(4000, 3000)), UTType.png.identifier), "Pictures/30a.png")
        var random = Seeded(state: 3), longest = 0.0, stopped = 0
        for round in 0..<rounds {
            let converter = try await Film.converter(folder, film(round % 3 == 0 ? .proRes : .hevc, maxShortSide: 2160))
            let task = Task { try await converter.run() }
            try await Task.sleep(for: .milliseconds(Int.random(in: 0...700, using: &random)))
            if round % 5 == 0 { converter.pause() }
            let started = Date()
            task.cancel()
            do {
                try FileManager.default.removeItem(at: try await task.value.file)
            } catch ConversionFailure.cancelled { stopped += 1 }
            longest = max(longest, Date().timeIntervalSince(started))
            #expect(names(folder).isEmpty, "\(names(folder))")
        }
        print("stopped \(stopped) of \(rounds), at most \(String(format: "%.2f", longest)) s")
        #expect(stopped > rounds / 2 && (Self.runsOnCI || longest <= 1))
    }
}
