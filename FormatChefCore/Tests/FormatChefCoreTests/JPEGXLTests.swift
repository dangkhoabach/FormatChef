import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// JPEG XL, written by `cjxl` and read back by macOS.
@Suite(.enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct JPEGXLTests {
    let folder: Folder
    init() throws { folder = try Folder() }

    /// Noise and a ramp, so that a pixel out of place shows; its right half is half see-through where there is alpha.
    func picture(width: Int = 160, height: Int = 120, deep: Bool = false, alpha: Bool = false, space: CFString = CGColorSpace.displayP3) throws -> CGImage {
        let channels = alpha ? 4 : 3, samples = width * height * channels
        var random = SystemRandomNumberGenerator()
        var values = [UInt16](repeating: 0, count: samples)
        for pixel in 0..<width * height {
            for channel in 0..<3 { values[pixel * channels + channel] = UInt16(pixel % width * 60000 / width) &+ UInt16.random(in: 0...3000, using: &random) }
            if alpha { values[pixel * channels + 3] = pixel % width < width / 2 ? .max : 0x8080 }
        }
        let data = deep ? values.withUnsafeBytes { Data($0) } : Data(values.map { UInt8($0 >> 8) })
        let info = (alpha ? CGImageAlphaInfo.last : .none).rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let size = deep ? 2 : 1
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8 * size, bitsPerPixel: 8 * size * channels, bytesPerRow: width * channels * size,
                                    space: CGColorSpace(name: space)!, bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    func write(_ image: CGImage, _ name: String, _ type: UTType, _ properties: [CFString: Any] = [:]) throws -> URL {
        let file = folder.file(name)
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return file
    }

    let details: [CFString: Any] = [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 21.03, kCGImagePropertyGPSLatitudeRef: "N"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test camera"],
    ]

    func convert(_ file: URL, to format: OutputFormat = .jxl, _ settings: ImageSettings, crop: CropArea? = nil) async throws -> (file: URL, size: PixelSize?, log: [String]) {
        let info = try await tools.inspect(file)
        let converter = Converter(ConversionRequest(source: file, info: info, settings: ConversionSettings(format: format, image: settings), options: FileOptions(crop: crop)), tools: tools, temporaryFiles: folder.temporaryFiles)
        let result = try await converter.run()
        return (result.file, result.size, converter.currentLog.commands)
    }

    func open(_ file: URL) throws -> (image: CGImage, properties: [CFString: Any]) {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        return (try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]))
    }

    /// Largest difference between two pictures, of 65535, with colours and see-through parts as they are.
    func difference(_ one: CGImage, _ two: CGImage) throws -> Int {
        let samples = { (image: CGImage) throws -> [UInt16] in
            var values = [UInt16](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(data: &values, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 8, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return values
        }
        return zip(try samples(one), try samples(two)).map { abs(Int($0) - Int($1)) }.max() ?? .max
    }

    @Test func aJPEGIsPackedAndComesBackByteForByte() async throws {
        let jpeg = try write(picture(width: 800, height: 600), "Photo.jpg", .jpeg, details.merging([kCGImagePropertyOrientation: 6]) { $1 })
        let packed = try await convert(jpeg, ImageSettings(lossless: true))
        #expect(packed.file.lastPathComponent == "Photo.jxl" && packed.size == PixelSize(600, 800) && packed.log.count == 2)
        let sizes = try [jpeg, packed.file].map { try FileManager.default.attributesOfItem(atPath: $0.path)[.size] as! Int }
        #expect(sizes[1] < sizes[0])
        let info = try await tools.inspect(packed.file)
        #expect(info.formatName == "JXL" && info.imageSize == PixelSize(600, 800) && info.holdsJPEG == true)
        let properties = try open(packed.file).properties
        #expect((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:01:02 03:04:05")
        #expect((properties[kCGImagePropertyProfileName] as? String)?.contains("P3") == true)

        let back = try await convert(packed.file, to: .jpeg, ImageSettings(quality: 10))
        #expect(back.file.lastPathComponent == "Photo 2.jpg" && back.size == PixelSize(600, 800) && FileManager.default.contentsEqual(atPath: jpeg.path, andPath: back.file.path))
        // Asked to be made anew, or smaller, it is a new JPEG.
        for settings in [ImageSettings(quality: 10, lossless: false), ImageSettings(resize: .percent(50)), ImageSettings(keepsMetadata: false)] {
            #expect(try await convert(packed.file, to: .jpeg, settings).log.isEmpty)
        }
    }

    @Test func aPackedJPEGWithoutDetailsHasNone() async throws {
        let jpeg = try write(picture(width: 300, height: 200), "a.jpg", .jpeg, details.merging([kCGImagePropertyOrientation: 6]) { $1 })
        let packed = try await convert(jpeg, ImageSettings(keepsMetadata: false, lossless: true))
        let (image, properties) = try open(packed.file)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil && (properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] == nil)
        // Still upright, and still the same picture.
        let info = try await tools.inspect(packed.file)
        #expect(info.imageSize == PixelSize(200, 300) && info.holdsJPEG == nil)
        #expect(try difference(image, open(jpeg).image) < 1500)
    }

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func everyPixelStays(deep: Bool, alpha: Bool) async throws {
        let original = try picture(deep: deep, alpha: alpha)
        let file = try write(original, "a.png", .png, details)
        let new = try await convert(file, ImageSettings(lossless: true))
        let (image, properties) = try open(new.file)
        #expect(try difference(image, original) <= (alpha ? 1 : 0), "\(deep) \(alpha)")
        #expect(image.bitsPerComponent == (deep ? 16 : 8))
        #expect((properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] as? Double == 21.03)
        #expect((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "Test camera")
    }

    @Test func smallerCroppedAndUpright() async throws {
        let file = try write(picture(width: 400, height: 200), "a.jpg", .jpeg, details.merging([kCGImagePropertyOrientation: 6]) { $1 })
        let new = try await convert(file, ImageSettings(resize: .longSide(100), quality: 70, keepsMetadata: false), crop: CropArea(x: 0, y: 0, width: 1, height: 0.5))
        #expect(new.size == PixelSize(100, 100))
        let info = try await tools.inspect(new.file)
        #expect(info.imageSize == PixelSize(100, 100) && info.holdsJPEG == nil)
        #expect(try open(new.file).properties[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test func qualityDecidesTheSize() async throws {
        let file = try write(picture(width: 600, height: 400), "a.png", .png)
        var sizes: [Int64] = []
        for quality in [40, 80, 95] {
            let new = try await convert(file, ImageSettings(quality: quality)).file
            sizes.append(try #require(try await tools.inspect(new).fileSize))
        }
        #expect(sizes == sizes.sorted() && Set(sizes).count == 3)
    }

    /// Colours come out as they went in, in every kind of colour space.
    @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.adobeRGB1998, CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_HLG, CGColorSpace.rommrgb].map { $0 as String })
    func colorsStay(space: String) async throws {
        let original = try picture(deep: true, space: space as CFString)
        let file = try write(original, "a.tiff", .tiff)
        let image = try open(try await convert(file, ImageSettings(lossless: true)).file).image
        #expect(try difference(image, original) < 700, "\(space)")
    }

    @Test func grayAndFourInks() async throws {
        for (name, space, channels) in [("gray", CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, 1), ("inks", CGColorSpaceCreateDeviceCMYK(), 4)] {
            let data = Data((0..<100 * 80 * channels).map { UInt8($0 / channels % 100 * 2) })
            let image = try #require(CGImage(width: 100, height: 80, bitsPerComponent: 8, bitsPerPixel: 8 * channels, bytesPerRow: 100 * channels, space: space, bitmapInfo: [], provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            for type in [UTType.tiff, .jpeg] {
                let file = try write(image, "\(name).\(type.preferredFilenameExtension!)", type)
                let new = try await convert(file, ImageSettings(lossless: true))
                #expect(try difference(open(new.file).image, open(file).image) < 2000, "\(name) \(type)")
            }
        }
    }

    @Test func whatIsNoJPEGXLHoldsNoJPEG() throws {
        for (name, bytes) in [("empty", []), ("bare", [0xFF, 0x0A, 1, 2, 3, 4, 5, 6, 7, 8]), ("loop", [0, 0, 0, 0xC] + Array("JXL ".utf8) + [0, 0, 0, 2] + Array("abcd".utf8) + Array(repeating: 0xFF, count: 40))] as [(String, [UInt8])] {
            let file = folder.file(name)
            try Data(bytes).write(to: file)
            #expect(!JPEGXL.holdsJPEG(file))
        }
    }
}
