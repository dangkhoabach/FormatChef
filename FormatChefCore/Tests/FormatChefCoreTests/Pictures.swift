import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// Pictures the tests draw themselves, so none is kept with them.
enum Drawn {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// `size` is how it is shown; `orientation` says how it lies in the file, as a camera held sideways writes it.
    static func image(_ size: PixelSize, orientation: Int = 1, space: CGColorSpace = sRGB, isTransparent: Bool = false, draw: (CGContext) -> Void) -> CGImage {
        let isLying = orientation >= 5, stored = isLying ? PixelSize(size.height, size.width) : size
        let alpha: CGImageAlphaInfo = isTransparent ? .premultipliedLast : .noneSkipLast
        let context = CGContext(data: nil, width: stored.width, height: stored.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
        switch orientation {
        case 3: context.translateBy(x: CGFloat(stored.width), y: CGFloat(stored.height)); context.rotate(by: .pi)
        // Turned back by a quarter, so that a turn forward shows it upright.
        case 6: context.translateBy(x: CGFloat(stored.width), y: 0); context.rotate(by: .pi / 2)
        case 8: context.translateBy(x: 0, y: CGFloat(stored.height)); context.rotate(by: -.pi / 2)
        default: break
        }
        draw(context)
        return context.makeImage()!
    }

    static func data(_ image: CGImage, _ type: String = UTType.jpeg.identifier, orientation: Int = 1, quality: Double = 0.9, isProgressive: Bool = false) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil), "\(type)")
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: quality]
        if isProgressive { properties[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: true] }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination), "\(type)")
        return data as Data
    }

    /// One picture with a number in it that can be read again out of a small film, whichever way it was turned or cut: a square in the
    /// middle and what is around it, eight greys each.
    static func numbered(_ number: Int, _ size: PixelSize, orientation: Int = 1) -> CGImage {
        image(size, orientation: orientation) { context in
            let grey = { (digit: Int) in CGColor(srgbRed: CGFloat(20 + digit * 30) / 255, green: CGFloat(20 + digit * 30) / 255, blue: CGFloat(20 + digit * 30) / 255, alpha: 1) }
            context.setFillColor(grey(number / 8 % 8))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            let side = CGFloat(min(size.width, size.height)) / 3
            context.setFillColor(grey(number % 8))
            context.fill(CGRect(x: (CGFloat(size.width) - side) / 2, y: (CGFloat(size.height) - side) / 2, width: side, height: side))
        }
    }

    /// Like a photograph to an encoder: soft areas, many edges, noise.
    static func photo(_ number: Int, _ size: PixelSize) -> CGImage {
        let width = size.width, height = size.height
        var pixels = [UInt32](repeating: 0, count: width * height), state = UInt64(number) &* 0x9E37_79B9_7F4A_7C15 | 1
        func random() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
        return pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let shift = CGFloat(number % 100) / 100
            let gradient = CGGradient(colorSpace: sRGB, colorComponents: [0.2 + 0.5 * shift, 0.45, 0.8, 1, 0.85, 0.6, 0.3 + 0.4 * shift, 1, 0.1, 0.25, 0.12, 1], locations: [0, 0.5, 1], count: 3)!
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: CGFloat(width) * shift, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            for step in 0..<400 {
                let value = random(), side = CGFloat(20 + Int(value >> 24 & 255)) * CGFloat(width) / 4000
                context.setFillColor(CGColor(srgbRed: CGFloat(value & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value >> 16 & 255) / 255, alpha: 0.35))
                context.fillEllipse(in: CGRect(x: CGFloat(Int(value >> 32 & 0xFFFF) % width), y: CGFloat(Int(value >> 48) % height), width: side * CGFloat(1 + step % 3), height: side))
            }
            let words = bytes.bindMemory(to: UInt32.self)
            for index in words.indices { let noise = UInt32(random() & 7); words[index] = (words[index] & 0x00F8_F8F8) | (noise | noise << 8 | noise << 16) | 0xFF00_0000 }
            return context.makeImage()!
        }
    }
}

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

extension Folder {
    func write(_ data: Data, _ names: String...) throws { try write(data, names) }

    func write(_ data: Data, _ names: [String]) throws {
        for name in names {
            try FileManager.default.createDirectory(at: file(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file(name))
        }
    }
}

/// Everything about the files in a folder that must not change: their names, bytes, dates and extended attributes.
struct Fingerprint: Equatable {
    var files: [String: String] = [:]

    init(_ folder: URL) throws {
        for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let path = folder.appendingPathComponent(name).path
            var info = stat()
            try #require(lstat(path, &info) == 0)
            var names = [CChar](repeating: 0, count: 4096)
            let length = listxattr(path, &names, names.count, 0)
            let attributes = names.prefix(max(0, length)).split(separator: 0).map { key -> String in
                let key = String(decoding: key.map(UInt8.init(bitPattern:)), as: UTF8.self)
                var value = [UInt8](repeating: 0, count: 4096)
                let count = getxattr(path, key, &value, value.count, 0, 0)
                return "\(key)=\(value.prefix(max(0, count)))"
            }.sorted()
            let content = info.st_mode & S_IFMT == S_IFREG ? SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: path))).description : ""
            files[name] = "\(content) \(info.st_mode) \(info.st_ino) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) \(info.st_birthtimespec.tv_sec) \(attributes)"
        }
    }
}

/// Makes a film of the pictures in a folder, which lies beside it, the way the app will.
struct Film {
    var result: ConversionResult
    var log: Converter.Log

    static func converter(_ folder: Folder, _ settings: ConversionSettings, _ sequence: SequenceSettings = SequenceSettings(), options: FileOptions = FileOptions(), onProgress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }) async throws -> Converter {
        let (pictures, list) = try #require(try await SequenceScanner.read(SequenceScanner.list([folder.file("Pictures")])))
        var options = options
        options.sequence = SequenceOptions(pictures: pictures, settings: sequence)
        let request = ConversionRequest(source: pictures.source, info: .sequence(options.sequence!), settings: settings, options: options, pictures: list.files(sequence))
        return Converter(request, tools: tools, temporaryFiles: folder.temporaryFiles, onProgress: onProgress)
    }

    static func make(_ folder: Folder, _ settings: ConversionSettings, _ sequence: SequenceSettings = SequenceSettings(), options: FileOptions = FileOptions()) async throws -> Film {
        let converter = try await converter(folder, settings, sequence, options: options)
        return Film(result: try await converter.run(), log: converter.currentLog)
    }

    /// All frames of a film, one after the other, as ffmpeg gives them without changing any colours.
    static func pixels(_ file: URL, _ format: String, filters: String = "null") async throws -> Data {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChefTests-\(UUID().uuidString).raw")
        defer { try? FileManager.default.removeItem(at: output) }
        let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-i", file.path, "-map", "0:v:0", "-vf", filters, "-fps_mode", "passthrough", "-pix_fmt", format, "-f", "rawvideo", output.path]).run()
        try #require(exit.succeeded, "\(exit.errorLines.joined(separator: "\n"))")
        return try Data(contentsOf: output)
    }

    /// The numbers `Drawn.numbered` put into the pictures, out of the brightness of the film.
    static func numbers(_ file: URL, _ size: PixelSize) async throws -> [Int] {
        let data = [UInt8](try await pixels(file, "gray", filters: "extractplanes=y"))
        func digit(_ luma: UInt8) -> Int {
            let gray = (Double(luma) - 16) * 255 / 219
            return Int(((gray - 20) / 30).rounded())
        }
        // Beside the square in the middle, but near enough to be in every shape.
        let across = size.shortSide * 28 / 100
        return stride(from: 0, to: data.count - size.pixels + 1, by: size.pixels).map { start in
            let middle = start + size.height / 2 * size.width + size.width / 2
            return digit(data[middle - across]) * 8 + digit(data[middle])
        }
    }
}
