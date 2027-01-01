import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Files that hold one picture in several sizes.
enum IconFile {
    private static let icoSides = [16, 24, 32, 48, 64, 128, 256]
    /// What each size is called in an ICNS. Those for sharp screens are twice as large as what they stand for.
    private static let icnsTypes: [(type: String, side: Int)] = [
        ("icp4", 16), ("icp5", 32), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512), ("ic10", 1024),
    ]

    static func largestSide(_ format: OutputFormat) -> Int { format == .ico ? 256 : 1024 }

    /// The sizes that go in: none larger than the picture is, but always the smallest.
    static func sides(_ format: OutputFormat, upTo side: Int) -> [Int] {
        let all = format == .ico ? icoSides : Set(icnsTypes.map(\.side)).sorted()
        return all.filter { $0 <= max(side, all[0]) }
    }

    static func data(_ image: CGImage, _ format: OutputFormat) -> Data? {
        let sides = sides(format, upTo: max(image.width, image.height))
        let pictures = Dictionary(uniqueKeysWithValues: sides.compactMap { side in square(image, side).map { (side, $0) } })
        guard pictures.count == sides.count else { return nil }
        return format == .ico ? ico(sides.reversed().compactMap { pictures[$0] }) : icns(pictures)
    }

    /// Written here: ImageIO gives up on a file with all seven sizes. The largest is a PNG, as Windows wants it; the
    /// others are bitmaps, which the oldest programs read too.
    private static func ico(_ pictures: [CGImage]) -> Data? {
        let entries = pictures.compactMap { $0.width == 256 ? png($0) : bitmap($0) }
        guard entries.count == pictures.count else { return nil }
        var head = little(UInt16(0)) + little(UInt16(1)) + little(UInt16(entries.count)), offset = 6 + 16 * entries.count
        for (picture, entry) in zip(pictures, entries) {
            // 256 doesn't fit in a byte and is written as 0.
            let side = UInt8(truncatingIfNeeded: picture.width)
            head += Data([side, side, 0, 0]) + little(UInt16(1)) + little(UInt16(32)) + little(UInt32(entry.count)) + little(UInt32(offset))
            offset += entry.count
        }
        return entries.reduce(head, +)
    }

    /// The pixels from the bottom up, and then one bit each that says which of them can't be seen.
    private static func bitmap(_ image: CGImage) -> Data? {
        let side = image.width
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let maskRow = (side + 31) / 32 * 4
        var colors = Data(capacity: pixels.count), mask = Data(count: maskRow * side)
        for (row, y) in (0..<side).reversed().enumerated() {
            for x in 0..<side {
                let at = (y * side + x) * 4, alpha = Int(pixels[at + 3])
                if alpha == 0 { mask[row * maskRow + x / 8] |= 0x80 >> (x % 8) }
                for channel in [2, 1, 0] { colors.append(alpha == 0 ? 0 : UInt8(min(255, (Int(pixels[at + channel]) * 255 + alpha / 2) / alpha))) }
                colors.append(UInt8(alpha))
            }
        }
        let header = little(UInt32(40)) + little(UInt32(side)) + little(UInt32(side * 2)) + little(UInt16(1)) + little(UInt16(32)) + Data(count: 24)
        return header + colors + mask
    }

    private static func little(_ number: some FixedWidthInteger) -> Data { withUnsafeBytes(of: number.littleEndian) { Data($0) } }

    /// Written here: ImageIO leaves out the sizes for sharp screens, and with them the largest.
    private static func icns(_ pictures: [Int: CGImage]) -> Data? {
        var blocks = Data()
        for (type, side) in icnsTypes {
            guard let picture = pictures[side] else { continue }
            guard let png = png(picture) else { return nil }
            blocks += Data(type.utf8) + bigEndian(png.count + 8) + png
        }
        return Data("icns".utf8) + bigEndian(blocks.count + 8) + blocks
    }

    private static func bigEndian(_ number: Int) -> Data { withUnsafeBytes(of: UInt32(number).bigEndian) { Data($0) } }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The whole picture in the middle of a square, with nothing around it.
    private static func square(_ image: CGImage, _ side: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let scale = Double(side) / Double(max(image.width, image.height)), width = Double(image.width) * scale, height = Double(image.height) * scale
        context.draw(image, in: CGRect(x: (Double(side) - width) / 2, y: (Double(side) - height) / 2, width: width, height: height))
        return context.makeImage()
    }
}
