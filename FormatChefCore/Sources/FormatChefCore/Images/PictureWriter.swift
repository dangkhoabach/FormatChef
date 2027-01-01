import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One picture on its way into a new file: read once, and written as often as it takes to find the right quality.
final class PictureWriter: @unchecked Sendable {
    private let file: URL
    private let source: CGImageSource
    private let format: OutputFormat
    private let settings: ImageSettings
    private let crop: CropArea?
    /// Those that go in, by their places in the original. Only a TIFF and a PDF hold more than one.
    private let pages: [Int]
    /// A single one is kept; a scan of many pages is never in memory as a whole.
    private var only: ImageConverter.Picture?

    init(_ file: URL, format: OutputFormat, settings: ImageSettings, crop: CropArea?) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw ConversionFailure.unreadable }
        self.file = file
        self.source = source
        self.format = format
        self.crop = crop
        let count = [.tiff, .pdf].contains(format) ? ImageConverter.pageCount(source) : 1
        pages = count > 1 ? Array(0..<count) : [CGImageSourceGetPrimaryImageIndex(source)]
        var settings = settings
        // Nothing larger goes into an icon.
        if format.isIcon {
            let largest = IconFile.largestSide(format)
            settings.resize = if case .longSide(let side) = settings.resize { .longSide(min(side, largest)) } else { .longSide(largest) }
        }
        self.settings = settings
    }

    /// The new file, and the size of its first picture.
    func data(quality: Int) throws -> (data: Data, size: PixelSize) {
        try autoreleasepool {
            switch format {
            case .webp:
                let picture = try picture(pages[0])
                guard let data = WebPEncoder.encode(picture.image, quality: quality) else { throw ConversionFailure.encoder(message: format.name) }
                return (WebPEncoder.adding(ImageConverter.rawDetails(picture.metadata), to: data, size: picture.size), picture.size)
            case .ico, .icns:
                let picture = try picture(pages[0])
                guard let data = IconFile.data(picture.image, format), let side = IconFile.sides(format, upTo: picture.size.longSide).last else { throw ConversionFailure.encoder(message: format.name) }
                return (data, PixelSize(side, side))
            case .pdf: return try pdf(quality: quality)
            default: return try throughImageIO(quality: quality)
            }
        }
    }

    private func picture(_ page: Int) throws -> ImageConverter.Picture {
        if let only { return only }
        let picture = try ImageConverter.read(source, at: page, settings: settings, crop: crop, hasManyPages: pages.count > 1)
        if pages.count == 1 { only = picture }
        return picture
    }

    private func throughImageIO(quality: Int) throws -> (Data, PixelSize) {
        // Into memory first: given a file, ImageIO writes to one with a name of its own beside it, and leaves that there when the disk is full.
        let data = NSMutableData()
        guard let type = ImageConverter.typeIdentifier(format),
              let destination = CGImageDestinationCreateWithData(data, type as CFString, pages.count, nil) else { throw ConversionFailure.encoder(message: format.name) }
        var size: PixelSize?
        for page in pages {
            try autoreleasepool {
                let picture = try picture(page)
                size = size ?? picture.size
                var properties = picture.metadata
                properties[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100
                // A scan of many pages would grow a hundredfold otherwise. Nothing is lost by it.
                if pages.count > 1 { properties[kCGImagePropertyTIFFDictionary] = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]).merging([kCGImagePropertyTIFFCompression: 5]) { $1 } }
                let maps = GainMap.formats.contains(format) ? GainMap.read(from: source, at: page, orientation: ImageConverter.orientation(of: source, at: page), crop: crop, scale: picture.scale) : []
                if !maps.isEmpty { properties.merge(GainMap.strength(CGImageSourceCopyPropertiesAtIndex(source, page, nil) as? [CFString: Any] ?? [:])) { $1 } }
                let isFlat = format == .jpeg || format == .bmp
                CGImageDestinationAddImage(destination, isFlat && ImageConverter.hasAlpha(picture.image) ? try ImageConverter.onWhite(picture.image) : picture.image, properties as CFDictionary)
                for map in maps { CGImageDestinationAddAuxiliaryDataInfo(destination, map.type, map.info as CFDictionary) }
            }
        }
        guard let size, CGImageDestinationFinalize(destination) else { throw ConversionFailure.encoder(message: format.name) }
        return (data as Data, size)
    }

    // MARK: - PDF

    /// A page for each picture, as large as the picture says it is, or as A4 at most when it doesn't say.
    private func pdf(quality: Int) throws -> (Data, PixelSize) {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw ConversionFailure.encoder(message: format.name) }
        var size: PixelSize?
        for page in pages {
            try autoreleasepool {
                let picture = try picture(page)
                size = size ?? picture.size
                let properties = CGImageSourceCopyPropertiesAtIndex(source, page, nil) as? [CFString: Any], own = properties?[kCGImagePropertyDPIWidth] as? Double ?? 0
                // 72 is what programs write that know nothing about it.
                let dotsPerPoint = own > 73 ? own * picture.scale / 72 : max(1, Double(picture.size.longSide) / 842)
                var box = CGRect(x: 0, y: 0, width: Double(picture.size.width) / dotsPerPoint, height: Double(picture.size.height) / dotsPerPoint)
                context.beginPage(mediaBox: &box)
                context.draw(try content(picture, page, quality: quality), in: box)
                context.endPage()
            }
        }
        context.closePDF()
        guard let size, data.length > 0 else { throw ConversionFailure.encoder(message: format.name) }
        return (data as Data, size)
    }

    /// A JPEG goes in as it is. What lost nothing before, and what is see-through, loses nothing here; all else becomes a JPEG.
    private func content(_ picture: ImageConverter.Picture, _ page: Int, quality: Int) throws -> CGImage {
        let type = CGImageSourceGetType(source) as String? ?? ""
        let isWhole = crop == nil && picture.scale == 1 && ImageConverter.orientation(of: source, at: page) == 1
        if type == UTType.jpeg.identifier, isWhole, settings.maxBytes == nil, let file = try? Data(contentsOf: file), let jpeg = Self.withoutDetails(file), let image = Self.image(jpeg) { return image }
        guard !ImageConverter.hasAlpha(picture.image), settings.maxBytes != nil || !Self.exactTypes.contains(type) else { return picture.image }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return picture.image }
        CGImageDestinationAddImage(destination, picture.image, [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let image = Self.image(jpeg as Data) else { return picture.image }
        return image
    }

    private static let exactTypes: Set<String> = [
        UTType.png.identifier, UTType.gif.identifier, UTType.bmp.identifier, UTType.tiff.identifier, UTType.ico.identifier, UTType.icns.identifier, "com.adobe.photoshop-image", "com.truevision.tga-image",
    ]

    private static func image(_ jpeg: Data) -> CGImage? {
        CGDataProvider(data: jpeg as CFData).flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }

    /// The JPEG without what it says about place and camera, which nobody would look for in a PDF, and without other pictures behind it.
    static func withoutDetails(_ jpeg: Data) -> Data? {
        let bytes = [UInt8](jpeg)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var kept: [UInt8] = [0xFF, 0xD8], position = 2
        while position + 4 <= bytes.count, bytes[position] == 0xFF {
            let mark = bytes[position + 1]
            if mark == 0xFF { position += 1; continue }
            if mark == 0xD9 { return Data(kept + [0xFF, 0xD9]) }
            var end = position + 2 + Int(bytes[position + 2]) << 8 + Int(bytes[position + 3])
            guard end <= bytes.count else { return nil }
            if mark == 0xDA {
                // The picture itself goes on up to a mark that is neither a stuffed byte nor a restart.
                while end + 1 < bytes.count, !(bytes[end] == 0xFF && bytes[end + 1] != 0 && !(0xD0...0xD7).contains(bytes[end + 1])) { end += 1 }
                if end + 1 >= bytes.count { end = bytes.count }
            }
            let content = bytes[(position + 4)..<max(position + 4, min(end, position + 16))]
            let isColor = mark == 0xE2 && content.starts(with: "ICC_PROFILE".utf8)
            let isDetail = (0xE1...0xEF).contains(mark) && mark != 0xEE && !isColor || mark == 0xFE
            if !isDetail { kept += bytes[position..<end] }
            position = end
        }
        // Broken off before its end.
        return Data(kept + [0xFF, 0xD9])
    }
}
