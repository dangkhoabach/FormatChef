import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// On a thread of its own: waiting for the end would hold up one of the few that tasks share.
private func everything(_ input: FileHandle) async throws -> Data {
    try await withCheckedThrowingContinuation { done in
        Thread.detachNewThread { done.resume(with: Result { try input.readToEnd() ?? Data() }) }
    }
}

/// Single frames as ffmpeg gets them, without ffmpeg.
struct FrameFeederTests {
    /// Every frame that comes out of the pipe, each by itself.
    private func frames(_ files: [URL], _ shape: FrameShape) async throws -> [[UInt8]] {
        let feeder = FrameFeeder(files, shape: shape, tools: tools), input = feeder.pipe.fileHandleForReading
        async let all = everything(input)
        let outcome = await feeder.run()
        let data = [UInt8](try await all)
        #expect(outcome == .done && data.count == shape.bytes * files.count)
        return stride(from: 0, to: data.count, by: shape.bytes).map { Array(data[$0..<min($0 + shape.bytes, data.count)]) }
    }

    /// Red, green, blue and transparency at a place in a frame, as shares of its width and height.
    private func color(_ frame: [UInt8], _ shape: FrameShape, _ x: Double, _ y: Double) -> [Int] {
        let column = Int(Double(shape.size.width) * x), row = Int(Double(shape.size.height) * y)
        if shape.pixels == .bgra {
            let start = (row * shape.size.width + column) * 4
            return [2, 1, 0, 3].map { Int(frame[start + $0]) }
        }
        let start = shape.size.pixels + row / 2 * shape.size.width + column / 2 * 2
        return YCbCr.toRGB(Double(frame[row * shape.size.width + column]), Double(frame[start]), Double(frame[start + 1])).map { Int($0.rounded()) } + [255]
    }

    /// A different colour in each corner: which way is up can be told.
    private static let corners: [(x: Double, y: Double, color: [Int])] = [(0.1, 0.1, [200, 40, 40]), (0.9, 0.1, [40, 180, 40]), (0.1, 0.9, [40, 40, 200]), (0.9, 0.9, [200, 200, 40])]

    private static func cornered(_ size: PixelSize, orientation: Int = 1) -> CGImage {
        Drawn.image(size, orientation: orientation) { context in
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            for corner in corners {
                context.setFillColor(CGColor(srgbRed: CGFloat(corner.color[0]) / 255, green: CGFloat(corner.color[1]) / 255, blue: CGFloat(corner.color[2]) / 255, alpha: 1))
                // Counted from below.
                context.fill(CGRect(x: corner.x < 0.5 ? 0 : size.width * 3 / 4, y: corner.y < 0.5 ? size.height * 3 / 4 : 0, width: size.width / 4, height: size.height / 4))
            }
        }
    }

    private func isNear(_ one: [Int], _ other: [Int], _ most: Int) -> Bool { zip(one, other).allSatisfy { abs($0 - $1) <= most } }

    @Test(arguments: [1, 3, 6, 8], [FrameShape.Pixels.nv12, .bgra])
    func everyPictureStandsUpright(orientation: Int, pixels: FrameShape.Pixels) async throws {
        let folder = try Folder(), upright = PixelSize(480, 640)
        // The Mac's own decoder, ImageIO with a JPEG, and ImageIO with another kind.
        try folder.write(try Drawn.data(Self.cornered(upright, orientation: orientation), orientation: orientation), "a.jpg")
        try folder.write(try Drawn.data(Self.cornered(upright, orientation: orientation), orientation: orientation, isProgressive: true), "b.jpg")
        try folder.write(try Drawn.data(Self.cornered(upright, orientation: orientation), UTType.tiff.identifier, orientation: orientation), "c.tiff")
        let shape = FrameShape(size: PixelSize(240, 320), pixels: pixels)
        for frame in try await frames(["a.jpg", "b.jpg", "c.tiff"].map(folder.file), shape) {
            for corner in Self.corners { let found = color(frame, shape, corner.x, corner.y); #expect(isNear(found, corner.color, 4), "\(corner) is \(found)") }
        }
    }

    @Test(arguments: [FrameShape.Pixels.nv12, .bgra], [false, true])
    func picturesOfAnotherShapeAreSeenWholeOrFillTheFrame(pixels: FrameShape.Pixels, fills: Bool) async throws {
        let folder = try Folder()
        try folder.write(try Drawn.data(Self.cornered(PixelSize(400, 800))), "tall.jpg")
        try folder.write(try Drawn.data(Self.cornered(PixelSize(800, 400), orientation: 6), orientation: 6), "turned.jpg")
        try folder.write(try Drawn.data(Self.cornered(PixelSize(400, 800)), UTType.png.identifier), "tall.png")
        let shape = FrameShape(size: PixelSize(320, 240), pixels: pixels, fills: fills)
        let found = try await frames(["tall.jpg", "turned.jpg", "tall.png"].map(folder.file), shape)
        for tall in [found[0], found[2]] {
            if fills {
                // Only the grey middle is left of it, from edge to edge.
                for (x, y) in [(0.3, 0.02), (0.7, 0.98), (0.5, 0.5)] { #expect(isNear(color(tall, shape, x, y), [128, 128, 128], 4)) }
            } else {
                #expect(isNear(color(tall, shape, 0.1, 0.5), [0, 0, 0], 1) && isNear(color(tall, shape, 0.9, 0.5), [0, 0, 0], 1))
                // 120 pixels wide, in the middle.
                #expect(isNear(color(tall, shape, 0.34, 0.1), Self.corners[0].color, 4) && isNear(color(tall, shape, 0.66, 0.9), Self.corners[3].color, 4))
            }
        }
        #expect(isNear(color(found[1], shape, fills ? 0.02 : 0.1, 0.5), [128, 128, 128], 4))
    }

    /// Drawn on what is there, and never enlarged.
    @Test func smallPicturesKeepTheirSize() async throws {
        let folder = try Folder(), shape = FrameShape(size: PixelSize(640, 480), pixels: .nv12)
        for (name, type) in [("a.jpg", UTType.jpeg), ("a.png", .png)] { try folder.write(try Drawn.data(Self.cornered(PixelSize(160, 120)), type.identifier), name) }
        for frame in try await frames([folder.file("a.jpg"), folder.file("a.png")], shape) {
            #expect(isNear(color(frame, shape, 0.36, 0.5), [0, 0, 0], 1) && isNear(color(frame, shape, 0.39, 0.39), Self.corners[0].color, 4) && isNear(color(frame, shape, 0.5, 0.5), [128, 128, 128], 4))
        }
    }

    @Test func whatIsSeeThroughStaysSoOrLiesOnWhite() async throws {
        let folder = try Folder(), size = PixelSize(200, 100)
        let glass = Drawn.image(size, isTransparent: true) { context in
            context.setFillColor(CGColor(srgbRed: 200.0 / 255, green: 40.0 / 255, blue: 40.0 / 255, alpha: 0.5))
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        for (name, type) in [("a.png", UTType.png), ("a.heic", .heic), ("a.tiff", .tiff)] { try folder.write(try Drawn.data(glass, type.identifier, quality: 1), name) }
        let files = ["a.png", "a.heic", "a.tiff"].map(folder.file)
        let clear = FrameShape(size: PixelSize(200, 200), pixels: .bgra, keepsAlpha: true)
        for frame in try await frames(files, clear) {
            // The colour as it was, not darkened; nothing where there was nothing, bars included.
            #expect(isNear(color(frame, clear, 0.25, 0.5), [200, 40, 40, 128], 4) && color(frame, clear, 0.75, 0.5)[3] == 0 && color(frame, clear, 0.5, 0.1)[3] == 0, "\(color(frame, clear, 0.25, 0.5))")
        }
        for pixels in [FrameShape.Pixels.nv12, .bgra] {
            let solid = FrameShape(size: PixelSize(200, 200), pixels: pixels)
            for frame in try await frames(files, solid) {
                #expect(isNear(color(frame, solid, 0.25, 0.5), [228, 148, 148], 4) && isNear(color(frame, solid, 0.75, 0.5), [255, 255, 255], 2) && isNear(color(frame, solid, 0.5, 0.1), [0, 0, 0], 1))
            }
        }
    }

    // MARK: - Damaged pictures

    @Test(arguments: ["jpg", "progressive.jpg", "png", "heic", "tiff", "webp"], ["cut", "overwritten", "empty", "text"])
    func aDamagedPictureEndsItAndIsNamed(kind: String, damage: String) async throws {
        // macOS shows neither, and no program can tell: a TIFF or WebP without a sum of its own.
        guard damage != "overwritten" || !["tiff", "webp"].contains(kind) else { return }
        let folder = try Folder(), image = Drawn.photo(1, PixelSize(640, 480))
        var data = switch kind {
        case "png": try Drawn.data(image, UTType.png.identifier)
        case "heic": try Drawn.data(image, UTType.heic.identifier)
        case "tiff": try Drawn.data(image, UTType.tiff.identifier)
        case "webp": try #require(WebPEncoder.encode(image, quality: 80))
        default: try Drawn.data(image, isProgressive: kind != "jpg")
        }
        try folder.write(data, "1.\(kind)", "2.\(kind)", "4.\(kind)", "5.\(kind)")
        switch damage {
        case "cut": data = data.prefix(data.count * 6 / 10)
        case "overwritten": data.replaceSubrange((data.count / 2)..<(data.count / 2 + 2000), with: Data(repeating: 0xFF, count: 2000))
        case "empty": data = Data()
        default: data = Data("no picture".utf8)
        }
        try folder.write(data, "3.\(kind)")
        for pixels in [FrameShape.Pixels.nv12, .bgra] {
            let feeder = FrameFeeder((1...5).map { folder.file("\($0).\(kind)") }, shape: FrameShape(size: PixelSize(320, 240), pixels: pixels), tools: tools)
            let input = feeder.pipe.fileHandleForReading
            async let all = everything(input)
            #expect(await feeder.run() == .unreadable(folder.file("3.\(kind)")))
            _ = try await all
        }
    }

    @Test func soundOnesAreNotTakenForDamaged() throws {
        let image = Drawn.photo(1, PixelSize(320, 240)), folder = try Folder()
        #expect(PictureCheck.isWholePNG(try Drawn.data(image, UTType.png.identifier)))
        // Something after the last block is nobody's business.
        #expect(PictureCheck.isWholePNG(try Drawn.data(image, UTType.png.identifier) + Data(count: 50)))
        #expect(!PictureCheck.isWholePNG(Data()) && !PictureCheck.isWholePNG(Data(count: 30)))
        let heic = try Drawn.data(image, UTType.heic.identifier)
        try folder.write(heic, "a.heic")
        try folder.write(heic.dropLast(1), "b.heic")
        try folder.write(Data(), "c.heic")
        // A box that goes on until the end of the file, and one whose length needs eight bytes.
        try folder.write(heic + Data([0, 0, 0, 0]) + Data("free1234".utf8) + Data([0, 0, 0, 1]), "d.heic")
        try folder.write(heic + Data([0, 0, 0, 1]) + Data("free".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 20, 1, 2, 3, 4]), "e.heic")
        try folder.write(heic + Data([0, 0, 0, 1]) + Data("free".utf8) + Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), "f.heic")
        #expect(["a", "b", "c", "d", "e", "f"].map { PictureCheck.hasWholeBoxes(folder.file("\($0).heic")) } == [true, false, true, true, true, false])
    }

    /// Far into the film, too: each thread has drawn many pictures by then.
    @Test(arguments: [0.3, 0.6, 0.95]) func aPictureCutShortIsNamedLateInTheFilm(share: Double) async throws {
        let folder = try Folder(), data = try Drawn.data(Drawn.photo(1, PixelSize(640, 480))), names = (1...80).map { "\($0).jpg" }
        try folder.write(data, names)
        try folder.write(data.prefix(Int(Double(data.count) * share)), "70.jpg")
        let feeder = FrameFeeder(names.map(folder.file), shape: FrameShape(size: PixelSize(320, 240), pixels: .nv12), tools: tools)
        let input = feeder.pipe.fileHandleForReading
        async let all = everything(input)
        #expect(await feeder.run() == .unreadable(folder.file("70.jpg")))
        _ = try await all
    }

    /// One after the other with the same decoder, as in a long film.
    @Test(.enabled(if: JPEGReader.isThere)) func theMacsDecoderRefusesWhatIsCutShort() throws {
        let reader = try #require(JPEGReader())
        for size in [PixelSize(160, 120), PixelSize(640, 480), PixelSize(1920, 1080)] {
            let shape = FrameShape(size: PixelSize(160, 120), pixels: .nv12), placement = Placement(size, in: shape)
            var frame = [UInt8](repeating: 0, count: shape.bytes)
            for number in 0..<3 {
                let data = try Drawn.data(Drawn.photo(number, size)), header = try #require(JPEGReader.Header(data))
                func outcome(_ data: Data) -> JPEGReader.Outcome {
                    frame.withUnsafeMutableBytes { reader.draw(data, header, isP3: false, orientation: 1, at: placement, in: shape, to: $0.baseAddress!) }
                }
                for share in stride(from: 0.2, to: 1, by: 0.1) {
                    #expect(outcome(data) == .drawn)
                    #expect(outcome(data.prefix(Int(Double(data.count) * share))) == .refused, "\(size) cut at \(share)")
                }
                // Cameras and programs write more behind the end.
                #expect(outcome(data + Data(repeating: 0, count: 5000)) == .drawn && outcome(data + data.prefix(3000)) == .drawn)
            }
        }
    }

    /// The fast way must not go missing on the Macs it is for. Virtual machines, as on CI, don't have it.
    @Test(.enabled(if: EncoderChip.current == .appleSilicon && ProcessInfo.processInfo.environment["CI"] == nil))
    func theMacsOwnDecoderPassesItsTrial() {
        let started = Date()
        #expect(JPEGReader.isThere)
        print("the trial of the JPEG decoder took \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    }

    @Test func onlyPlainJPEGsGoToTheMacsDecoder() throws {
        let image = Drawn.photo(1, PixelSize(320, 240))
        let plain = try Drawn.data(image, quality: 0.8), header = try #require(JPEGReader.Header(plain))
        #expect(header.size == PixelSize(320, 240))
        #expect(JPEGReader.Header(try Drawn.data(image, isProgressive: true)) == nil)
        #expect(JPEGReader.Header(try Drawn.data(Drawn.photo(1, PixelSize(321, 240)))) == nil)
        #expect(JPEGReader.Header(try Drawn.data(image, UTType.png.identifier)) == nil && JPEGReader.Header(Data()) == nil)
        // Cut anywhere before its size, it is none; nothing is read beyond its end.
        for length in 0..<min(700, plain.count) { _ = JPEGReader.Header(plain.prefix(length)) }
    }

    // MARK: - Where a picture lies

    @Test func aPictureNeverLeavesALineAtTheEdge() {
        for (width, height) in [(4000, 3000), (4032, 3024), (6000, 4000), (5472, 3648), (1365, 767), (3024, 4032), (1000, 999)] {
            for side in [2160, 1080, 720, 481] {
                let picture = PixelSize(width, height), size = CommandPlanner.outputSize(of: picture, maxShortSide: side)
                for fills in [false, true] {
                    let placement = Placement(picture, in: FrameShape(size: size, pixels: .nv12, fills: fills))
                    #expect(placement.size == size && placement.x == 0 && placement.y == 0, "\(picture) in \(size): \(placement)")
                }
            }
        }
        // A panorama is whole with bars, or fills the frame and loses its ends.
        let whole = Placement(PixelSize(8000, 1000), in: FrameShape(size: PixelSize(1920, 1080), pixels: .nv12))
        #expect(whole.size == PixelSize(1920, 240) && whole.x == 0 && whole.y == 420)
        let filled = Placement(PixelSize(8000, 2000), in: FrameShape(size: PixelSize(1920, 1080), pixels: .nv12, fills: true))
        #expect(filled.size == PixelSize(4320, 1080) && filled.x == -1200 && filled.visible == .init(x: 0, y: 0, size: PixelSize(1920, 1080)))
        // Next to nothing in one direction is still something.
        #expect(Placement(PixelSize(10_000, 1), in: FrameShape(size: PixelSize(100, 100), pixels: .nv12)).visible.size == PixelSize(100, 2))
    }

    // MARK: - Pausing, stopping, and an ffmpeg that is gone

    private func numbered(_ folder: Folder, _ count: Int) throws -> [URL] {
        let data = try (0..<8).map { try Drawn.data(Drawn.numbered($0, PixelSize(320, 240))) }
        return try (0..<count).map { try folder.write(data[$0 % 8], "\($0).jpg"); return folder.file("\($0).jpg") }
    }

    @Test func aPauseHoldsBackTheNextFrames() async throws {
        let folder = try Folder(), files = try numbered(folder, 60), shape = FrameShape(size: PixelSize(320, 240), pixels: .nv12), seen = Seen()
        let feeder = FrameFeeder(files, shape: shape, tools: tools) { seen.add(Double($0)) }, input = feeder.pipe.fileHandleForReading
        feeder.pause()
        async let all = everything(input)
        async let outcome = feeder.run()
        try await Task.sleep(for: .milliseconds(200))
        #expect(seen.all.isEmpty)
        feeder.resume()
        #expect(await outcome == .done)
        #expect(try await all.count == shape.bytes * 60 && seen.all == (1...60).map(Double.init))
    }

    @Test func itEndsWhenItIsStoppedOrNobodyReads() async throws {
        let folder = try Folder(), files = try numbered(folder, 40), shape = FrameShape(size: PixelSize(320, 240), pixels: .nv12)
        // Paused, and nobody reads: stopping still gets through.
        let paused = FrameFeeder(files, shape: shape, tools: tools)
        paused.pause()
        async let first = paused.run()
        try await Task.sleep(for: .milliseconds(50))
        paused.stop()
        #expect(await first == .stopped)

        let alone = FrameFeeder(files, shape: shape, tools: tools)
        try alone.pipe.fileHandleForReading.close()
        #expect(await alone.run() == .refused)

        let cancelled = FrameFeeder(files, shape: shape, tools: tools)
        cancelled.pause()
        let task = Task { await cancelled.run() }
        task.cancel()
        #expect(await task.value == .stopped)
    }

    private final class Room: @unchecked Sendable {
        private let lock = NSLock()
        private var inside = 0, most = 0, visits = 0
        func enter() { lock.withLock { inside += 1; visits += 1; most = max(most, inside) } }
        func leave() { lock.withLock { inside -= 1 } }
        var seen: (most: Int, visits: Int) { lock.withLock { (most, visits) } }
    }

    /// A busy Mac may take seconds for a large picture. Whoever stops the film doesn't wait for it, nor for those in line behind it.
    @Test func stoppingWaitsForNoPicture() async throws {
        let folder = try Folder(), slow = folder.file("slow"), names = (0..<8).map { "\($0).jpg" }
        try folder.write(Data("#!/bin/sh\nexec sleep 60\n".utf8), "slow")
        try folder.write(try Drawn.data(Self.cornered(PixelSize(320, 240))), names)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        var tools = tools
        tools.ffmpeg = slow
        let feeder = FrameFeeder(names.map(folder.file), shape: FrameShape(size: PixelSize(320, 240), pixels: .bgra), tools: tools)
        let run = Task { await feeder.run() }
        try await Task.sleep(for: .milliseconds(300))
        let started = Date()
        run.cancel()
        #expect(await run.value == .stopped)
        #expect(Date().timeIntervalSince(started) < 20)
    }

    @Test func nobodyGetsMemoryOnceItIsOver() throws {
        let budget = MemoryBudget(100)
        #expect(try budget.with(60) { true })
        budget.close()
        #expect(throws: CancellationError.self) { try budget.with(60) {} }
    }

    /// Two of 60 don't fit into 100; one that needs more than there is gets its turn alone.
    @Test func largePicturesWaitForEachOther() async {
        let budget = MemoryBudget(100), room = Room()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    await withCheckedContinuation { done in
                        Thread.detachNewThread {
                            for bytes in [60, 60, 1000, 60, 60] { try? budget.with(bytes) { room.enter(); usleep(2000); room.leave() } }
                            done.resume()
                        }
                    }
                }
            }
        }
        #expect(room.seen == (1, 20))
    }
}

/// BT.709 with the narrow range, counted with fractions: reading whole numbers back would add an error of its own.
enum YCbCr {
    static func toRGB(_ y: Double, _ cb: Double, _ cr: Double, scale: Double = 1) -> [Double] {
        let luma = (y / scale - 16) / 219, blue = (cb / scale - 128) / 224, red = (cr / scale - 128) / 224
        return [luma + 1.5748 * red, luma - 0.187_324 * blue - 0.468_124 * red, luma + 1.8556 * blue].map { min(1, max(0, $0)) * 255 }
    }
}
