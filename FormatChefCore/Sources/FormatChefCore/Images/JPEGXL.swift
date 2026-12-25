import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What libjxl's two programs are handed, and what they are told. macOS reads JPEG XL but doesn't write it.
enum JPEGXL {
    /// Enough for one picture; several are converted side by side.
    private static let threads = "--num_threads=4"

    // MARK: - A JPEG packed into JPEG XL

    /// Whether the file goes in as it is: the JPEG's own data, packed tighter. Nothing may be changed about it.
    static func packs(_ source: URL, settings: ImageSettings, crop: CropArea?) -> Bool {
        guard settings.lossless == true, settings.resize == .original, crop == nil, let picture = CGImageSourceCreateWithURL(source as CFURL, nil) else { return false }
        return CGImageSourceGetType(picture) as String? == UTType.jpeg.identifier
    }

    /// Without its details the JPEG can't be put together again: its picture data still stays as it is.
    static func packing(_ source: URL, keepsMetadata: Bool) -> [String] {
        [source.path, "--lossless_jpeg=1", threads, "--quiet"]
            + (keepsMetadata ? [] : ["-x", "strip=exif", "-x", "strip=xmp", "-x", "strip=jumbf", "--allow_jpeg_reconstruction=0"])
    }

    /// Whether a JPEG is made by unpacking the one in there.
    static func unpacks(_ info: MediaInfo, settings: ConversionSettings, crop: CropArea?) -> Bool {
        settings.image.lossless != false && info.canGiveJPEGBack(settings, crop: crop)
    }

    static func unpacking(_ source: URL) -> [String] { [source.path, "--output_format=jpg", threads, "--quiet"] }

    /// Looks for the box with what it takes to put the JPEG together again.
    static func holdsJPEG(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        var position: UInt64 = 0
        while (try? handle.seek(toOffset: position)) != nil, let header = try? handle.read(upToCount: 16), header.count >= 8 {
            let type = String(decoding: header[4..<8], as: UTF8.self)
            // A bare picture without boxes starts with FF 0A.
            if position == 0, type != "JXL " { return false }
            if type == "jbrd" { return true }
            let short = header[..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let size = short == 1 && header.count == 16 ? header[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } : short
            // 0: up to the end of the file.
            guard size >= 8, position <= UInt64.max - size else { return false }
            position += size
        }
        return false
    }

    // MARK: - Pixels

    /// Writes the picture's pixels to the folder with its colours and details beside them, and gives the arguments that read them.
    /// They go as they are, in the picture's own colours and depth.
    static func pixels(of picture: ImageConverter.Picture, settings: ImageSettings, in folder: URL) throws -> [String] {
        let image = picture.image, isDeep = image.bitsPerComponent > 8, hasAlpha = ImageConverter.hasAlpha(image)
        let own = image.colorSpace.flatMap { space -> CGColorSpace? in
            guard !CGColorSpaceUsesExtendedRange(space) else { return nil }
            return space.model == .rgb || space.model == .monochrome && !hasAlpha ? space : nil
        }
        let space = own ?? CGColorSpace(name: CGColorSpace.sRGB)!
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

        var arguments = [file.path, threads, "--quiet"]
        if settings.lossless == true { arguments += ["--distance=0"] } else { arguments += ["--quality=\(min(settings.quality, 99))"] }
        arguments += try color(space, in: folder)
        for (key, data) in ImageConverter.rawDetails(picture.metadata) {
            let file = folder.appendingPathComponent(key)
            try data.write(to: file)
            arguments += ["-x", "\(key)=\(file.path)"]
        }
        return arguments
    }

    private static func color(_ space: CGColorSpace, in folder: URL) throws -> [String] {
        let known: [CFString: String] = [
            CGColorSpace.sRGB: "sRGB", CGColorSpace.displayP3: "DisplayP3", CGColorSpace.itur_2100_PQ: "Rec2100PQ", CGColorSpace.itur_2100_HLG: "Rec2100HLG",
        ]
        if let name = space.name, let own = known[name] { return ["-x", "color_space=\(own)"] }
        guard let profile = space.copyICCData() as Data? else { return ["-x", "color_space=\(space.model == .monochrome ? "Gra_D65_Rel_SRG" : "sRGB")"] }
        let file = folder.appendingPathComponent("profile.icc")
        try profile.write(to: file)
        return ["-x", "icc_pathname=\(file.path)"]
    }
}
