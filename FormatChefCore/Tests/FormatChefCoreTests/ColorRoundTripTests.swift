import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// Plain colours come out of the film as they went in, whatever the picture's own colour space was.
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct ColorRoundTripTests {
    /// All of them in sRGB; in a Display P3 picture the same colours have other numbers.
    private static let colors: [[Int]] = [
        [255, 255, 255], [0, 0, 0], [128, 128, 128], [200, 40, 40], [40, 180, 40], [40, 40, 200], [210, 200, 40], [40, 190, 200],
        [190, 50, 180], [230, 180, 150], [90, 60, 40], [20, 60, 90],
    ]
    private static let size = PixelSize(640, 480)

    private static func patches(_ space: String) -> CGImage {
        Drawn.image(size, space: CGColorSpace(name: space as CFString)!) { context in
            for (number, color) in colors.enumerated() {
                context.setFillColor(CGColor(srgbRed: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255, blue: CGFloat(color[2]) / 255, alpha: 1))
                context.fill(CGRect(x: number % 4 * 160, y: 480 - (number / 4 + 1) * 160, width: 160, height: 160))
            }
        }
    }

    /// What a file really says at a place, in sRGB, counted with fractions: whole numbers in a larger colour space are further apart than in sRGB.
    private static func stored(_ file: URL, _ x: Int, _ y: Int) throws -> [Double] {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), space = try #require(image.colorSpace)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
        let color = try #require(CGColor(colorSpace: space, components: pixel.prefix(3).map { CGFloat($0) / 255 } + [1])?.converted(to: CGColorSpace(name: CGColorSpace.extendedSRGB)!, intent: .relativeColorimetric, options: nil)?.components)
        return color.prefix(3).map { min(1, max(0, Double($0))) * 255 }
    }

    @Test(arguments: [VideoCodec.h264, .hevc, .proRes], [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998].map { $0 as String })
    func coloursStayTheSame(codec: VideoCodec, space: String) async throws {
        let folder = try Folder(), image = Self.patches(space)
        // The Mac's own decoder where it takes the file, ImageIO for the others.
        try folder.write(try Drawn.data(image, quality: 0.85), "Pictures/1.jpg", "Pictures/2.jpg")
        try folder.write(try Drawn.data(image, UTType.png.identifier), "Pictures/3.png", "Pictures/4.png")
        try folder.write(try Drawn.data(image, UTType.tiff.identifier), "Pictures/5.tiff")
        let film = try await Film.make(folder, ConversionSettings(format: .mov, video: VideoSettings(codec: codec, rate: .quality(.best))))
        let info = try await tools.inspect(film.result.file)
        #expect(info.video?.colorSpace == "bt709" && info.video?.colorTransfer == "iec61966-2-1" && info.video?.colorRange == "tv")

        let isDeep = codec == .proRes, format = isDeep ? "yuv422p10le" : "yuv420p", data = try await Film.pixels(film.result.file, format)
        let values: [Double] = isDeep ? data.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map { Double($0) } } : data.map { Double($0) }
        let pixels = Self.size.pixels, chroma = isDeep ? pixels / 2 : pixels / 4, frame = pixels + 2 * chroma
        #expect(values.count == frame * 5)
        var most = 0.0
        for (number, name) in ["1.jpg", "2.jpg", "3.png", "4.png", "5.tiff"].enumerated() {
            for index in Self.colors.indices {
                let x = index % 4 * 160 + 80, y = index / 4 * 160 + 80, wanted = try Self.stored(folder.file("Pictures/\(name)"), x, y)
                // Of a lossy kind, near what was drawn; or the comparison is worth nothing.
                #expect(zip(wanted, Self.colors[index]).allSatisfy { abs($0 - Double($1)) < 8 })
                let start = number * frame, half = (isDeep ? y : y / 2) * Self.size.width / 2 + x / 2
                let found = YCbCr.toRGB(values[start + y * Self.size.width + x], values[start + pixels + half], values[start + pixels + chroma + half], scale: isDeep ? 4 : 1)
                let off = zip(found, wanted).map { abs($0 - $1) }.max()!
                most = max(most, off)
                #expect(off <= 2, "\(codec) \(space) picture \(number + 1): \(wanted) became \(found)")
            }
        }
        print("colours \(codec) \(space): \(String(format: "%.2f", most)) off at most")
    }
}
