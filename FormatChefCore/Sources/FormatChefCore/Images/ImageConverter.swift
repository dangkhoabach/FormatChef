import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import libwebp
import UniformTypeIdentifiers

/// Pictures, read and written by ImageIO, which only reads WebP and JPEG XL: libwebp writes the first here, `JPEGXL` has the second.
public enum ImageConverter {
    /// macOS reads AVIF since 13 and writes it since 26: before that, `AVIF` makes the file.
    public static let macWritesAVIF = (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains("public.avif")

    /// Nil when the file is no picture, or a moving one, which ffmpeg reads.
    public static func inspect(_ file: URL) -> MediaInfo? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image), CGImageSourceGetCount(source) > 0 else { return nil }
        let isAnimated = CGImageSourceGetCount(source) > 1 && [UTType.gif.identifier, UTType.png.identifier, UTType.webP.identifier].contains(identifier)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard !isAnimated, let size = size(of: source, at: index) else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? nil
        var info = MediaInfo(kind: .image, formatName: (type.preferredFilenameExtension ?? file.pathExtension).uppercased(), fileSize: bytes ?? 0, imageSize: size,
                         holdsJPEG: identifier == "public.jpeg-xl" && JPEGXL.holdsJPEG(file) ? true : nil)
        info.pageCount = pageCount(source) > 1 ? pageCount(source) : nil
        info.gainMap = GainMap.kind(in: source, at: index)
        return info
    }

    /// Other kinds hold several pictures too, but as sizes or versions of one.
    static func pageCount(_ source: CGImageSource) -> Int {
        CGImageSourceGetType(source) as String? == UTType.tiff.identifier ? CGImageSourceGetCount(source) : 1
    }

    /// Upright, as it is shown.
    private static func size(of source: CGImageSource, at index: Int) -> PixelSize? {
        (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]).flatMap(size)
    }

    static func size(_ properties: [CFString: Any]) -> PixelSize? {
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let isSideways = (properties[kCGImagePropertyOrientation] as? UInt32 ?? 1) >= 5
        return isSideways ? PixelSize(height, width) : PixelSize(width, height)
    }

    /// `enlarges`: a drawing of lines and areas is as sharp at any size.
    public static func outputSize(of size: PixelSize, resize: ImageResize, enlarges: Bool = false) -> PixelSize {
        let scale: Double = switch resize {
        case .original: 1
        case .longSide(let limit): min(enlarges ? .infinity : 1, Double(limit) / Double(max(size.longSide, 1)))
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
        case .bmp: UTType.bmp.identifier
        case .jp2: "public.jpeg-2000"
        case .psd: "com.adobe.photoshop-image"
        default: nil
        }
    }

    /// A picture as it will be written.
    struct Picture {
        var image: CGImage
        /// What ImageIO writes beside the pixels.
        var metadata: [CFString: Any]
        /// How much smaller it got, at most 1.
        var scale: Double
        var size: PixelSize { PixelSize(image.width, image.height) }
    }

    /// Reads the picture upright, cut out and at the size asked for.
    static func read(_ file: URL, settings: ImageSettings, crop: CropArea?) throws -> Picture {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw ConversionFailure.unreadable }
        return try read(source, at: CGImageSourceGetPrimaryImageIndex(source), settings: settings, crop: crop)
    }

    static func read(_ source: CGImageSource, at index: Int, settings: ImageSettings, crop: CropArea?, hasManyPages: Bool = false) throws -> Picture {
        guard let size = size(of: source, at: index) else { throw ConversionFailure.unreadable }
        let part = crop?.size(in: size) ?? size
        let wanted = outputSize(of: part, resize: settings.resize)
        // The whole picture, as large as it takes for the part to come out right.
        let whole = crop == nil ? wanted.longSide : Int((Double(size.longSide) * Double(wanted.longSide) / Double(part.longSide)).rounded())
        // Drawn upright, so the orientation tag is left out below.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: whole, kCGImageSourceShouldCacheImmediately: true,
        ]
        // Drawing blends what is half see-through: where every pixel has to stay, and for a scan of many pages, the picture is taken as it is in the file.
        let takesPixels = (settings.lossless == true || hasManyPages) && orientation(of: source, at: index) == 1 && wanted == size
        guard var image = takesPixels ? CGImageSourceCreateImageAtIndex(source, index, nil) : CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { throw ConversionFailure.unreadable }
        // Of a damaged HEIC macOS gives a picture without anything in it, and says so only here.
        guard image.dataProvider?.data != nil else { throw ConversionFailure.unreadable }
        // Of a HEIC macOS draws a picture with a see-through layer that the file doesn't have, and PNG, TIFF and PSD would store it.
        if !takesPixels, hasAlpha(image), let own = CGImageSourceCreateImageAtIndex(source, index, nil), !hasAlpha(own) { image = solid(image) }
        if let crop {
            let room = PixelSize(image.width, image.height), size = crop.size(in: room)
            let corner = CGPoint(x: (crop.x * Double(room.width)).rounded(), y: (crop.y * Double(room.height)).rounded())
            guard let cut = image.cropping(to: CGRect(origin: corner, size: CGSize(width: size.width, height: size.height))) else { throw ConversionFailure.unreadable }
            image = cut
        }
        return Picture(image: image, metadata: settings.keepsMetadata ? metadata(of: source, at: index) : [:], scale: min(1, Double(wanted.longSide) / Double(part.longSide)))
    }

    static func orientation(of source: CGImageSource, at index: Int) -> UInt32 {
        (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? UInt32 ?? 1
    }

    @discardableResult
    public static func convert(_ file: URL, to output: URL, format: OutputFormat, settings: ImageSettings, crop: CropArea? = nil) throws -> PixelSize {
        // Each picture's memory goes when it is done, not when the thread gets round to it.
        try autoreleasepool {
            let writer = try PictureWriter(file, format: format, settings: settings, crop: crop)
            let (data, size) = try writer.data(quality: settings.quality)
            try write(data, to: output)
            return size
        }
    }

    static func write(_ data: Data, to output: URL) throws {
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

    /// The pixels as a file that `cjxl` and ffmpeg read: in these colours, in the picture's own depth, and see-through where it is.
    static func writePixels(of image: CGImage, in space: CGColorSpace, to folder: URL) throws -> URL {
        let isDeep = image.bitsPerComponent > 8, hasAlpha = hasAlpha(image)
        let isGray = space.model == .monochrome, channels = (isGray ? 1 : 3) + (hasAlpha ? 1 : 0), depth = isDeep ? 16 : 8
        // Straight alpha, with the bytes of a sample from high to low.
        let layout = CGBitmapInfo(rawValue: (hasAlpha ? CGImageAlphaInfo.last : .none).rawValue | (isDeep ? CGBitmapInfo.byteOrder16Big.rawValue : 0))
        guard let format = vImage_CGImageFormat(bitsPerComponent: depth, bitsPerPixel: depth * channels, colorSpace: space, bitmapInfo: layout, renderingIntent: .relativeColorimetric),
              let buffer = try? vImage_Buffer(cgImage: image, format: format) else { throw ConversionFailure.unreadable }
        defer { buffer.free() }

        let file = folder.appendingPathComponent("picture.pam")
        let kind = (isGray ? "GRAYSCALE" : "RGB") + (hasAlpha ? "_ALPHA" : "")
        FileManager.default.createFile(atPath: file.path, contents: Data("P7\nWIDTH \(image.width)\nHEIGHT \(image.height)\nDEPTH \(channels)\nMAXVAL \(isDeep ? 65535 : 255)\nTUPLTYPE \(kind)\nENDHDR\n".utf8))
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            let row = image.width * channels * depth / 8
            for line in 0..<image.height {
                try handle.write(contentsOf: Data(bytesNoCopy: buffer.data + line * buffer.rowBytes, count: row, deallocator: .none))
            }
        } catch {
            throw ConversionFailure.diskFull
        }
        return file
    }

    /// The same pixels, without the word that some of them could be see-through.
    static func solid(_ image: CGImage) -> CGImage {
        let skipped: CGImageAlphaInfo? = switch image.alphaInfo { case .premultipliedLast, .last: .noneSkipLast; case .premultipliedFirst, .first: .noneSkipFirst; default: nil }
        guard let skipped, let space = image.colorSpace, let provider = image.dataProvider else { return image }
        let layout = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue | skipped.rawValue)
        return CGImage(
            width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow,
            space: space, bitmapInfo: layout, provider: provider, decode: nil, shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent) ?? image
    }

    /// For a film: in the colours ffmpeg takes it to be in, and black where it is see-through.
    static func writeOpaque(_ file: URL, to output: URL, longSide: Int) throws {
        try autoreleasepool {
            let image = try read(file, settings: ImageSettings(resize: .longSide(longSide), keepsMetadata: false), crop: nil).image
            guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ConversionFailure.unreadable }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let data = NSMutableData()
            guard let drawn = context.makeImage(), let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw ConversionFailure.unreadable }
            CGImageDestinationAddImage(destination, drawn, nil)
            guard CGImageDestinationFinalize(destination) else { throw ConversionFailure.encoder(message: "PNG") }
            try write(data as Data, to: output)
        }
    }

    /// JPEG has no transparency, BMP none that programs agree on, and what was see-through would come out black.
    static func onWhite(_ image: CGImage) throws -> CGImage {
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

    /// libwebp writes the picture alone. The details go behind it in blocks of their own, and a first block tells that they are there.
    static func adding(_ details: [(key: String, data: Data)], to file: Data, size: PixelSize) -> Data {
        guard !details.isEmpty, file.count > 20 else { return file }
        func bytes(_ number: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(number >> ($0 * 8) & 255) } }
        func block(_ name: String, _ content: [UInt8]) -> Data { Data(name.utf8) + bytes(content.count, 4) + content + (content.count % 2 == 0 ? [] : [0]) }
        var blocks = Data(file.dropFirst(12))
        // A picture with see-through parts has the first block already.
        if !blocks.starts(with: "VP8X".utf8) { blocks = block("VP8X", [0, 0, 0, 0] + bytes(size.width - 1, 3) + bytes(size.height - 1, 3)) + blocks }
        for (key, data) in details {
            blocks[blocks.startIndex + 8] |= key == "exif" ? 0x08 : 0x04
            blocks += block(key == "exif" ? "EXIF" : "XMP ", [UInt8](data))
        }
        return Data("RIFF".utf8) + bytes(blocks.count + 4, 4) + Data("WEBP".utf8) + blocks
    }
}
