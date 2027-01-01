import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

struct ImageConversionTests {
    /// Half red, half see-through, with a place and a camera in it.
    func makePicture(_ file: URL, _ width: Int = 400, _ height: Int = 300, type: UTType = .png, orientation: Int = 1) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                             bitmapInfo: (type == .png ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 21.03, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 105.85, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test lens"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    func properties(_ file: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// Icons and PDFs have sizes of their own (`NewPictureTests`).
    @Test(arguments: OutputFormat.formats(.image).filter { $0 != .jxl && $0 != .pdf && !$0.isIcon })
    func everyFormatReadsBack(format: OutputFormat) throws {
        let folder = try Folder()
        let source = folder.file("a.png"), output = folder.file("b")
        try makePicture(source)
        #expect(try ImageConverter.convert(source, to: output, format: format, settings: ImageSettings(resize: .longSide(200))) == PixelSize(200, 150))
        let info = try #require(ImageConverter.inspect(output))
        #expect(info.imageSize == PixelSize(200, 150) && info.kind == .image)
    }

    @Test func thePlaceGoesWithTheMetadataAndStaysWithout() throws {
        let folder = try Folder()
        let source = folder.file("a.jpg")
        try makePicture(source, type: .jpeg)
        for format in [OutputFormat.jpeg, .heic, .tiff, .png, .avif, .webp] {
            let kept = folder.file("kept.\(format.rawValue)"), dropped = folder.file("dropped.\(format.rawValue)")
            try ImageConverter.convert(source, to: kept, format: format, settings: ImageSettings())
            try ImageConverter.convert(source, to: dropped, format: format, settings: ImageSettings(keepsMetadata: false))
            #expect(try properties(kept)[kCGImagePropertyGPSDictionary] != nil, "\(format)")
            #expect(try properties(dropped)[kCGImagePropertyGPSDictionary] == nil, "\(format)")
            #expect((try properties(dropped)[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] == nil)
            #expect((try properties(kept)[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String == "Test lens", "\(format)")
            // WebP is always sRGB here.
            if format == .webp { continue }
            // Display P3 pictures would look dull without their profile.
            #expect((try properties(dropped)[kCGImagePropertyProfileName] as? String)?.contains("P3") == true, "\(format)")
        }
    }

    @Test func aSidewaysPictureComesOutUpright() throws {
        let folder = try Folder()
        let source = folder.file("a.jpg"), output = folder.file("b.jpg")
        try makePicture(source, type: .jpeg, orientation: 6)
        #expect(ImageConverter.inspect(source)?.imageSize == PixelSize(300, 400))
        #expect(try ImageConverter.convert(source, to: output, format: .jpeg, settings: ImageSettings()) == PixelSize(300, 400))
        #expect(ImageConverter.inspect(output)?.imageSize == PixelSize(300, 400))
    }

    @Test func seeThroughPartsTurnWhiteInJPEG() throws {
        let folder = try Folder()
        let source = folder.file("a.png"), output = folder.file("b.jpg")
        try makePicture(source)
        try ImageConverter.convert(source, to: output, format: .jpeg, settings: ImageSettings(quality: 100))
        let image = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(output as CFURL, nil)!, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -350, y: -100, width: 400, height: 300))
        #expect(pixel[0] > 250 && pixel[1] > 250 && pixel[2] > 250)
    }

    @Test func picturesAreNeverEnlargedByASide() {
        #expect(ImageConverter.outputSize(of: PixelSize(300, 200), resize: .longSide(1920)) == PixelSize(300, 200))
        #expect(ImageConverter.outputSize(of: PixelSize(4000, 3000), resize: .percent(25)) == PixelSize(1000, 750))
        #expect(ImageConverter.outputSize(of: PixelSize(1, 5000), resize: .longSide(100)) == PixelSize(1, 100))
    }

    @Test func aFileThatIsNoPictureIsNotOne() throws {
        let folder = try Folder()
        try Data("text".utf8).write(to: folder.file("a.jpg"))
        #expect(ImageConverter.inspect(folder.file("a.jpg")) == nil)
    }

    @Test func aSeeThroughWebPKeepsItsDetailsAndItsTransparency() throws {
        let folder = try Folder()
        let source = folder.file("a.png"), output = folder.file("b.webp")
        try makePicture(source, 401, 301)
        try ImageConverter.convert(source, to: output, format: .webp, settings: ImageSettings())
        #expect(try properties(output)[kCGImagePropertyGPSDictionary] != nil)
        let image = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(output as CFURL, nil)!, 0, nil))
        #expect(ImageConverter.hasAlpha(image) && image.width == 401 && image.height == 301)
    }
}
