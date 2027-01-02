import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// AVIF by the encoder in the app, as on a Mac before macOS 26, read back by macOS. The pictures and the checks are those of JPEG XL.
extension JPEGXLTests {
    func convertAsAnOlderMac(_ file: URL, _ settings: ImageSettings = ImageSettings(quality: 95), crop: CropArea? = nil) async throws -> (file: URL, size: PixelSize?, log: [String]) {
        let info = try await tools.inspect(file)
        let converter = Converter(ConversionRequest(source: file, info: info, settings: ConversionSettings(format: .avif, image: settings), options: FileOptions(crop: crop)), tools: tools, temporaryFiles: folder.temporaryFiles)
        converter.makesAVIF = true
        let result = try await converter.run()
        return (result.file, result.size, converter.currentLog.commands)
    }

    /// How far two pictures are apart on average, of 65535: what is lost on purpose is spread thin, a picture gone wrong is not.
    func distance(_ one: CGImage, _ two: CGImage) throws -> Int {
        let samples = { (image: CGImage) throws -> [UInt16] in
            var values = [UInt16](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(data: &values, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 8, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return values
        }
        let first = try samples(one), second = try samples(two)
        guard first.count == second.count, !first.isEmpty else { return .max }
        return zip(first, second).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / first.count
    }

    /// Sides that are odd, as half of all pictures have after they were made smaller.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aPictureKeepsItsSizeDepthAndWhatIsSeeThrough(deep: Bool, alpha: Bool) async throws {
        let original = try picture(width: 161, height: 121, deep: deep, alpha: alpha)
        let new = try await convertAsAnOlderMac(try write(original, "a.png", .png))
        let image = try open(new.file).image
        #expect(new.file.pathExtension == "avif" && new.size == PixelSize(161, 121) && PixelSize(image.width, image.height) == PixelSize(161, 121))
        #expect(ImageConverter.hasAlpha(image) == alpha && (image.bitsPerComponent > 8) == deep, "\(deep) \(alpha)")
        #expect(try distance(image, original) < 700, "\(deep) \(alpha)")
        // The picture, and once more for what is see-through.
        #expect(new.log.count == (alpha ? 2 : 1))
    }

    /// The colours that have a number in the file are named by it; the others bring their profile along.
    @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998, CGColorSpace.rommrgb, CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_HLG].map { $0 as String })
    func coloursStayWhatTheyAre(space: String) async throws {
        let original = try picture(deep: true, space: space as CFString)
        let image = try open(try await convertAsAnOlderMac(try write(original, "a.tiff", .tiff)).file).image
        #expect(image.colorSpace?.name == space as CFString, "\(space)")
        // The brightest colours are the furthest apart once they are drawn for a screen.
        let apart = try distance(image, original)
        #expect(apart < (space == CGColorSpace.itur_2100_PQ as String ? 1500 : 700), "\(space)")
        // As close as what a Mac that writes AVIF makes of it at the same quality.
        if ImageConverter.macWritesAVIF {
            let own = folder.file("own.avif")
            try ImageConverter.convert(try write(original, "b.tiff", .tiff), to: own, format: .avif, settings: ImageSettings(quality: 95))
            #expect(try apart <= distance(open(own).image, original) * 5 / 4, "\(space)")
        }
    }

    @Test func greyStaysGrey() async throws {
        let data = Data((0..<100 * 80).map { UInt8($0 % 100 * 2) })
        let grey = try #require(CGImage(width: 100, height: 80, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 100, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: [], provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let image = try open(try await convertAsAnOlderMac(try write(grey, "grey.tiff", .tiff)).file).image
        #expect(try distance(image, grey) < 700)
    }

    @Test func theDetailsGoAlongOrStayOut() async throws {
        let file = try write(picture(width: 400, height: 200), "a.jpg", .jpeg, details.merging([kCGImagePropertyOrientation: 6]) { $1 })
        let kept = try await convertAsAnOlderMac(file)
        let properties = try open(kept.file).properties
        // Upright, and no longer said to lie on its side.
        #expect(kept.size == PixelSize(200, 400) && properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
        #expect((properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] as? Double == 21.03)
        #expect((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:01:02 03:04:05")
        #expect((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "Test camera")

        let bare = try await convertAsAnOlderMac(file, ImageSettings(resize: .longSide(100), quality: 70, keepsMetadata: false), crop: CropArea(x: 0, y: 0, width: 1, height: 0.5))
        let without = try open(bare.file).properties
        #expect(bare.size == PixelSize(100, 100) && without[kCGImagePropertyGPSDictionary] == nil && without[kCGImagePropertyExifDictionary] == nil)
    }

    @Test func qualityAndALimitDecideTheSizeOfAnAVIF() async throws {
        let file = try write(picture(width: 600, height: 400, alpha: true), "a.png", .png)
        var sizes: [Int64] = []
        for quality in [40, 80, 95] {
            sizes.append(try await tools.inspect(try await convertAsAnOlderMac(file, ImageSettings(quality: quality)).file).fileSize)
        }
        #expect(sizes == sizes.sorted() && Set(sizes).count == 3)
        let limit = sizes[1] / 2, under = try await convertAsAnOlderMac(file, ImageSettings(maxBytes: limit))
        #expect(try await tools.inspect(under.file).fileSize <= limit && ImageConverter.hasAlpha(try open(under.file).image))
    }

    /// The encoder takes no picture taller than 8704: a page of the web goes in lying on its side, and comes out upright.
    @Test func aVeryTallPictureStaysUpright() async throws {
        let original = try picture(width: 120, height: 9000, alpha: true)
        let new = try await convertAsAnOlderMac(try write(original, "page.png", .png))
        // As every program shows it that follows the word in the file, the way photos of a phone are shown.
        let image = try ImageConverter.read(new.file, settings: ImageSettings(), crop: nil).image
        #expect(new.size == PixelSize(120, 9000) && PixelSize(image.width, image.height) == PixelSize(120, 9000) && ImageConverter.hasAlpha(image))
        #expect(try await tools.inspect(new.file).imageSize == PixelSize(120, 9000))
        #expect(try distance(image, original) < 700)
        // Larger than that in both directions, there is no way.
        let blank = try #require(CGImage(width: 9000, height: 9000, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 9000, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: Data(count: 9000 * 9000) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let huge = try write(blank, "huge.png", .png)
        await #expect(throws: ConversionFailure.self) { try await convertAsAnOlderMac(huge) }
        #expect(folder.names.sorted() == ["huge.png", "page.avif", "page.png"])
    }

    /// Every row a grey of its own and see-through to its own degree: the wrong part of what the encoder was given would show.
    func strip(_ width: Int, _ height: Int) throws -> CGImage {
        let data = Data((0..<width * height).flatMap { pixel -> [UInt8] in
            let row = pixel / width % 3, grey = UInt8(row * 100 + pixel % width % 50)
            return [grey, grey, grey, UInt8(255 - row * 60)]
        })
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// The encoder fails on fewer than four rows: a line, a strip or a single dot goes in with itself once more below it, which the file leaves out again.
    @Test(arguments: [(1, 1), (3, 1), (1, 3), (16, 2), (300, 1), (33, 3), (2, 9000)])
    func aLineOrAStripStaysWhatItIs(width: Int, height: Int) async throws {
        let original = try strip(width, height)
        let new = try await convertAsAnOlderMac(try write(original, "a.png", .png))
        let image = try ImageConverter.read(new.file, settings: ImageSettings(), crop: nil).image
        #expect(new.size == PixelSize(width, height) && PixelSize(image.width, image.height) == PixelSize(width, height) && ImageConverter.hasAlpha(image), "\(width) \(height)")
        #expect(try await tools.inspect(new.file).imageSize == PixelSize(width, height), "\(width) \(height)")
        #expect(try distance(image, original) < 700, "\(width) \(height)")
    }

    /// The encoder takes many times the size of a picture: one waits while there is no room, and gives back what it took.
    @Test func aPictureWaitsForRoomInMemory() async throws {
        let file = try write(picture(), "a.png", .png), info = try await tools.inspect(file), budget = MemoryBudget(1000)
        let waiting = { () -> Converter in
            let converter = Converter(ConversionRequest(source: file, info: info, settings: ConversionSettings(format: .avif, image: ImageSettings())), tools: tools, temporaryFiles: folder.temporaryFiles)
            (converter.makesAVIF, converter.memory) = (true, budget)
            return converter
        }
        #expect(budget.take(1000))
        let first = waiting(), second = waiting()
        let one = Task { try await first.run() }, two = Task { try await second.run() }
        try await Task.sleep(for: .milliseconds(500))
        #expect(first.currentLog.commands.isEmpty && second.currentLog.commands.isEmpty)
        // One that is given up while it waits leaves nothing.
        two.cancel()
        let given = await two.result
        #expect(throws: ConversionFailure.cancelled) { try given.get() }
        budget.give(1000)
        #expect(try await one.value.file.lastPathComponent == "a.avif" && folder.names.sorted() == ["a.avif", "a.png"])
        #expect(budget.take(1000))
    }

    /// ffmpeg reads what was put together here as a picture with a see-through part, the way browsers do.
    @Test func otherProgramsReadIt() async throws {
        let new = try await convertAsAnOlderMac(try write(picture(alpha: true), "a.png", .png, details))
        let back = folder.file("back.png")
        #expect(try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-xerror", "-i", new.file.path, back.path]).run().succeeded)
        #expect(try open(back).image.width == 160)
        // What ffmpeg's own file of the kind starts with.
        #expect(try Data(contentsOf: new.file).prefix(12).suffix(8) == Data("ftypavif".utf8))
    }
}
