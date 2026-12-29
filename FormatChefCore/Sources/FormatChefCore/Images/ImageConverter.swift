import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import libwebp
import UniformTypeIdentifiers

/// Pictures, read and written by ImageIO, which only reads WebP and JPEG XL: libwebp writes the first here, `JPEGXL` has the second.
public enum ImageConverter {
    /// Nil when the file is no picture, or a moving one, which ffmpeg reads.
    public static func inspect(_ file: URL) -> MediaInfo? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image), CGImageSourceGetCount(source) > 0 else { return nil }
        let isAnimated = CGImageSourceGetCount(source) > 1 && [UTType.gif.identifier, UTType.png.identifier, UTType.webP.identifier].contains(identifier)
        guard !isAnimated, let size = size(of: source) else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? nil
        return MediaInfo(kind: .image, formatName: (type.preferredFilenameExtension ?? file.pathExtension).uppercased(), fileSize: bytes ?? 0, imageSize: size,
                         holdsJPEG: identifier == "public.jpeg-xl" && JPEGXL.holdsJPEG(file) ? true : nil)
    }

    /// Upright, as it is shown.
    private static func size(of source: CGImageSource) -> PixelSize? {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        return (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]).flatMap(size)
    }

    static func size(_ properties: [CFString: Any]) -> PixelSize? {
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let isSideways = (properties[kCGImagePropertyOrientation] as? UInt32 ?? 1) >= 5
        return isSideways ? PixelSize(height, width) : PixelSize(width, height)
    }

    public static func outputSize(of size: PixelSize, resize: ImageResize) -> PixelSize {
        let scale: Double = switch resize {
        case .original: 1
        case .longSide(let limit): min(1, Double(limit) / Double(max(size.longSide, 1)))
        case .percent(let percent): Double(percent) / 100
        }
        return PixelSize(max(1, Int((Double(size.width) * scale).rounded())), max(1, Int((Double(size.height) * scale).rounded())))
    }

    static func typeIdentifier(_ format: OutputFormat) -> String? {
        switch format {
        case .jpeg: UTType.jpeg.identifier
        case .png: UTType.png.identifier
        case .heic: UTType.heic.identifier
        case .avif: "public.avif"
        case .tiff: UTType.tiff.identifier
        default: nil
        }
    }

    /// A picture as it will be written.
    struct Picture {
        var image: CGImage
        /// What ImageIO writes beside the pixels.
        var metadata: [CFString: Any]
        var size: PixelSize { PixelSize(image.width, image.height) }
    }

    /// Reads the picture upright, cut out and at the size asked for.
    static func read(_ file: URL, settings: ImageSettings, crop: CropArea?) throws -> Picture {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let size = size(of: source) else { throw ConversionFailure.unreadable }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let part = crop?.size(in: size) ?? size
        let wanted = outputSize(of: part, resize: settings.resize)
        // The whole picture, as large as it takes for the part to come out right.
        let whole = crop == nil ? wanted.longSide : Int((Double(size.longSide) * Double(wanted.longSide) / Double(part.longSide)).rounded())
        // Drawn upright, so the orientation tag is left out below.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: whole, kCGImageSourceShouldCacheImmediately: true,
        ]
        // Drawing blends what is half see-through: where every pixel has to stay, the picture is taken as it is in the file.
        let isUpright = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? UInt32 ?? 1 == 1
        let takesPixels = settings.lossless == true && isUpright && wanted == size
        guard var image = takesPixels ? CGImageSourceCreateImageAtIndex(source, index, nil) : CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { throw ConversionFailure.unreadable }
        // Of a damaged HEIC macOS gives a picture without anything in it, and says so only here.
        guard image.dataProvider?.data != nil else { throw ConversionFailure.unreadable }
        if let crop {
            let room = PixelSize(image.width, image.height), size = crop.size(in: room)
            let corner = CGPoint(x: (crop.x * Double(room.width)).rounded(), y: (crop.y * Double(room.height)).rounded())
            guard let cut = image.cropping(to: CGRect(origin: corner, size: CGSize(width: size.width, height: size.height))) else { throw ConversionFailure.unreadable }
            image = cut
        }
        return Picture(image: image, metadata: settings.keepsMetadata ? metadata(of: source, at: index) : [:])
    }

    @discardableResult
    public static func convert(_ file: URL, to output: URL, format: OutputFormat, settings: ImageSettings, crop: CropArea? = nil) throws -> PixelSize {
        // Each picture's memory goes when it is done, not when the thread gets round to it.
        try autoreleasepool {
            let picture = try read(file, settings: settings, crop: crop)
            var image = picture.image
            if format == .jpeg, hasAlpha(image) { image = try onWhite(image) }

            if format == .webp {
                guard let data = WebPEncoder.encode(image, quality: settings.quality) else { throw ConversionFailure.encoder(message: "WebP") }
                try write(data, to: output)
                return picture.size
            }
            // Into memory first: given a file, ImageIO writes to one with a name of its own beside it, and leaves that there when the disk is full.
            let data = NSMutableData()
            guard let type = typeIdentifier(format),
                  let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { throw ConversionFailure.encoder(message: format.name) }
            var properties = picture.metadata
            properties[kCGImageDestinationLossyCompressionQuality] = Double(settings.quality) / 100
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ConversionFailure.encoder(message: format.name) }
            try write(data as Data, to: output)
            return picture.size
        }
    }

    private static func write(_ data: Data, to output: URL) throws {
        do {
            try data.write(to: output)
        } catch {
            throw (error as? CocoaError)?.code == .fileWriteOutOfSpace ? ConversionFailure.diskFull : .cannotWrite(folder: output.deletingLastPathComponent().path)
        }
    }

    /// Camera, date, place and description, without what no longer holds for the new pixels.
    private static func metadata(of source: CGImageSource, at index: Int) -> [CFString: Any] {
        guard let all = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return [:] }
        var kept: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary] { kept[key] = all[key] }
        if var tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            tiff[kCGImagePropertyTIFFCompression] = nil
            kept[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = kept[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            kept[kCGImagePropertyExifDictionary] = exif
        }
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { kept[key] = all[key] }
        return kept
    }

    /// The details as the blocks a file holds them in, by the names `cjxl` has for them. ImageIO only writes those into pictures,
    /// so it is given a tiny one, and they are taken out of that.
    static func rawDetails(_ metadata: [CFString: Any]) -> [(key: String, data: Data)] {
        guard !metadata.isEmpty, let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let dot = context.makeImage() else { return [] }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return [] }
        CGImageDestinationAddImage(destination, dot, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return [] }

        let bytes = [UInt8](jpeg as Data)
        var blocks: [(String, Data)] = [], position = 2
        // Each block: FF, its kind, two bytes of length that count themselves.
        while position + 4 <= bytes.count, bytes[position] == 0xFF, bytes[position + 1] != 0xDA {
            let end = position + 2 + Int(bytes[position + 2]) << 8 + Int(bytes[position + 3])
            guard end <= bytes.count else { break }
            let content = bytes[(position + 4)..<end]
            for (key, mark) in [("exif", "Exif\0\0"), ("xmp", "http://ns.adobe.com/xap/1.0/\0")] where bytes[position + 1] == 0xE1 && content.starts(with: mark.utf8) {
                blocks.append((key, Data(content.dropFirst(mark.utf8.count))))
            }
            position = end
        }
        return blocks
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    }

    /// JPEG has no transparency, and what was see-through would come out black.
    private static func onWhite(_ image: CGImage) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ConversionFailure.unreadable }
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(area)
        context.draw(image, in: area)
        guard let flat = context.makeImage() else { throw ConversionFailure.unreadable }
        return flat
    }
}

enum WebPEncoder {
    /// `quality` 1 to 100. The picture is drawn into sRGB, the colour space of the web.
    static func encode(_ image: CGImage, quality: Int) -> Data? {
        let width = image.width, height = image.height, bytesPerRow = width * 4
        guard width > 0, height > 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // CGContext only draws premultiplied alpha; WebP stores it straight, or soft edges come out darker.
            var straight = vImage_Buffer(data: buffer.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
            return vImageUnpremultiplyData_RGBA8888(&straight, &straight, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        guard drawn else { return nil }
        var output: UnsafeMutablePointer<UInt8>?
        let size = pixels.withUnsafeBufferPointer { WebPEncodeRGBA($0.baseAddress, Int32(width), Int32(height), Int32(bytesPerRow), Float(quality), &output) }
        guard size > 0, let output else { return nil }
        defer { WebPFree(output) }
        return Data(bytes: output, count: size)
    }
}
