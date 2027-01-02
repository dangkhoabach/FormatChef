@preconcurrency import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes a frame of a picture, whatever kind it is: upright, in sRGB, at the size it has in the film. One for each thread.
final class PictureReader {
    enum Problem: Error {
        /// Damaged, or nothing macOS can make sense of.
        case unreadable
        /// The picture the camera put into its raw file is too small for the film: all raw files have to be developed.
        case needsDeveloping
    }

    /// What the threads share.
    final class Shared: @unchecked Sendable {
        let shape: FrameShape
        /// Makes pictures of what is in the raw files, rather than take those the camera put in. The two look different: never both in a film.
        let developsRaw: Bool
        let memory: MemoryBudget
        /// Whether a JPEG the Mac's decoder didn't take is damaged; slow.
        let isDamagedJPEG: @Sendable (URL) -> Bool
        /// Only used for one picture at a time, which `memory` sees to.
        lazy var developer = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])

        init(shape: FrameShape, developsRaw: Bool, memory: MemoryBudget, isDamagedJPEG: @escaping @Sendable (URL) -> Bool) {
            self.shape = shape
            self.developsRaw = developsRaw
            self.memory = memory
            self.isDamagedJPEG = isDamagedJPEG
        }
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let shared: Shared
    private let shape: FrameShape
    private lazy var jpegs = JPEGReader()
    /// Red, green and blue on their way to the colours of video.
    private lazy var canvas = [UInt8](repeating: 0, count: shape.size.pixels * 4)

    init(_ shared: Shared) {
        self.shared = shared
        shape = shared.shape
    }

    /// Fills the frame, which has room for `shape.bytes`.
    func read(_ file: URL, to frame: UnsafeMutableRawPointer) throws {
        // Each picture's memory goes when it is done, not when the thread ends.
        try autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(file as CFURL, options), let kind = CGImageSourceGetType(source) as String?, CGImageSourceGetCount(source) > 0 else { throw Problem.unreadable }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any], let size = ImageConverter.size(properties) else { throw Problem.unreadable }
            let placement = Placement(size, in: shape)

            if UTType(kind)?.conforms(to: .rawImage) == true, shared.developsRaw {
                return try shared.memory.withAll { try fill(frame) { try develop(file, at: placement, to: $0) } }
            }
            if kind == UTType.jpeg.identifier {
                if shape.pixels == .nv12, try drawJPEG(file, source, index, properties, at: placement, to: frame) { return }
                guard !shared.isDamagedJPEG(file) else { throw Problem.unreadable }
            }
            try shared.memory.with(size.pixels * 8 + shape.size.pixels * 4) {
                try fill(frame) { try draw(file, source, index, kind: kind, at: placement, to: $0) }
            }
        }
    }

    // MARK: - The Mac's own decoder

    /// False when the picture is none for it.
    private func drawJPEG(_ file: URL, _ source: CGImageSource, _ index: Int, _ properties: [CFString: Any], at placement: Placement, to frame: UnsafeMutableRawPointer) throws -> Bool {
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        // Only asked for its colours: nothing is decoded.
        let colors = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary)?.colorSpace?.name
        guard [1, 3, 6, 8].contains(orientation), colors == CGColorSpace.sRGB || colors == CGColorSpace.displayP3, let jpegs else { return false }
        guard let data = try? Data(contentsOf: file) else { throw Problem.unreadable }
        guard let header = JPEGReader.Header(data) else { return false }
        return try shared.memory.with(header.size.pixels * 3 + data.count) {
            jpegs.draw(data, header, isP3: colors == CGColorSpace.displayP3, orientation: orientation, at: placement, in: shape, to: frame) == .drawn
        }
    }

    // MARK: - ImageIO

    private func draw(_ file: URL, _ source: CGImageSource, _ index: Int, kind: String, at placement: Placement, to canvas: UnsafeMutableRawPointer) throws {
        let isPNG = kind == UTType.png.identifier, isRaw = UTType(kind)?.conforms(to: .rawImage) == true
        if isPNG { guard let data = try? Data(contentsOf: file), PictureCheck.isWholePNG(data) else { throw Problem.unreadable } }
        if ["public.heic", "public.heif", "public.avif"].contains(kind) { guard PictureCheck.hasWholeBoxes(file) else { throw Problem.unreadable } }

        // At the size it has in the film: far less work for macOS than the whole picture.
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: placement.size.longSide,
            kCGImageSourceShouldCacheImmediately: false, kCGImageSourceShouldCache: false,
        ]
        // Of a raw file only the picture the camera put into it, never one macOS makes of it.
        options[isRaw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways] = !isRaw
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { throw isRaw ? Problem.needsDeveloping : .unreadable }
        let isAsLarge = abs(picture.width - placement.size.width) <= 2 && abs(picture.height - placement.size.height) <= 2
        if isRaw, !isAsLarge { throw Problem.needsDeveloping }
        let hasAlpha = ImageConverter.hasAlpha(picture)

        let frame = shape.size
        memset(canvas, 0, frame.pixels * 4)
        guard let context = CGContext(data: canvas, width: frame.width, height: frame.height, bitsPerComponent: 8, bytesPerRow: frame.width * 4, space: Self.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw Problem.unreadable }
        // A row more or less by rounding is no reason to soften the whole picture.
        context.interpolationQuality = isAsLarge ? .none : .high
        // Counted from below.
        let area = CGRect(x: placement.x, y: frame.height - placement.y - placement.size.height, width: placement.size.width, height: placement.size.height)
        context.draw(picture, in: area)
        // A damaged one macOS draws without a word, and leaves nothing of it. Asking for its pixels tells, but takes many times the memory:
        // only where the middle is empty.
        let visible = placement.visible, middle = (visible.y + visible.size.height / 2) * frame.width + visible.x + visible.size.width / 2
        if canvas.load(fromByteOffset: middle * 4 + 3, as: UInt8.self) == 0, !isPNG, !hasAlpha || picture.dataProvider?.data == nil { throw Problem.unreadable }
        if hasAlpha, !shape.keepsAlpha {
            context.setBlendMode(.destinationOver)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(area)
        }
    }

    // MARK: - Raw files

    private func develop(_ file: URL, at placement: Placement, to canvas: UnsafeMutableRawPointer) throws {
        guard let filter = CIRAWFilter(imageURL: file) else { throw Problem.unreadable }
        filter.scaleFactor = Float(min(1, Double(placement.size.longSide) / Double(max(filter.nativeSize.width, filter.nativeSize.height, 1))))
        guard let image = filter.outputImage, !image.extent.isInfinite, !image.extent.isEmpty else { throw Problem.unreadable }
        let frame = shape.size, visible = placement.visible, extent = image.extent, strips = 16
        memset(canvas, 0, frame.pixels * 4)
        // The outermost pixels go on where the size came out a row short.
        let endless = image.clampedToExtent()
        // In strips: a whole picture at once takes up to 1.7 GB.
        for strip in 0..<strips {
            let top = visible.size.height * strip / strips, height = visible.size.height * (strip + 1) / strips - top
            guard height > 0 else { continue }
            let bounds = CGRect(x: extent.minX + CGFloat(visible.x - placement.x), y: extent.maxY - CGFloat(visible.y - placement.y + top + height), width: CGFloat(visible.size.width), height: CGFloat(height))
            shared.developer.render(endless, toBitmap: canvas + ((visible.y + top) * frame.width + visible.x) * 4, rowBytes: frame.width * 4, bounds: bounds, format: .BGRA8, colorSpace: Self.sRGB)
        }
        shared.developer.clearCaches()
    }

    // MARK: - From red, green and blue to what ffmpeg is given

    private func fill(_ frame: UnsafeMutableRawPointer, _ draw: (UnsafeMutableRawPointer) throws -> Void) throws {
        let size = shape.size
        guard shape.pixels == .nv12 else {
            try draw(frame)
            guard shape.keepsAlpha else { return }
            // Drawing multiplies transparency into the colours; ffmpeg wants them as they are, or soft edges come out darker. The order of the colours makes no difference.
            var pixels = vImage_Buffer(data: frame, height: vImagePixelCount(size.height), width: vImagePixelCount(size.width), rowBytes: size.width * 4)
            guard vImageUnpremultiplyData_RGBA8888(&pixels, &pixels, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else { throw Problem.unreadable }
            return
        }
        try canvas.withUnsafeMutableBytes { bytes in
            try draw(bytes.baseAddress!)
            var pixels = vImage_Buffer(data: bytes.baseAddress!, height: vImagePixelCount(size.height), width: vImagePixelCount(size.width), rowBytes: size.width * 4)
            var luma = vImage_Buffer(data: frame, height: vImagePixelCount(size.height), width: vImagePixelCount(size.width), rowBytes: size.width)
            var colors = vImage_Buffer(data: frame + size.pixels, height: vImagePixelCount(size.height / 2), width: vImagePixelCount(size.width / 2), rowBytes: size.width)
            var conversion = Self.toVideo
            guard vImageConvert_ARGB8888To420Yp8_CbCr8(&pixels, &luma, &colors, &conversion, [3, 2, 1, 0], vImage_Flags(kvImageDoNotTile)) == kvImageNoError else { throw Problem.unreadable }
        }
    }

    private static let toVideo: vImage_ARGBToYpCbCr = {
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        var conversion = vImage_ARGBToYpCbCr()
        vImageConvert_ARGBToYpCbCr_GenerateConversion(kvImage_ARGBToYpCbCrMatrix_ITU_R_709_2, &range, &conversion, kvImageARGB8888, kvImage420Yp8_CbCr8, vImage_Flags(kvImageNoFlags))
        return conversion
    }()
}

/// How much the threads may use at a time: fewer of them work side by side on large pictures than on small ones.
final class MemoryBudget: @unchecked Sendable {
    private let limit: Int
    private var used = 0, isClosed = false
    private let condition = NSCondition()

    init(_ limit: Int) { self.limit = limit }

    /// Waits until there is room. What is larger than all there is gets its turn when nothing else is going on.
    func with<Result>(_ bytes: Int, _ work: () throws -> Result) throws -> Result {
        let bytes = min(bytes, limit)
        condition.lock()
        while used > 0, used + bytes > limit, !isClosed { condition.wait() }
        guard !isClosed else {
            condition.unlock()
            throw CancellationError()
        }
        used += bytes
        condition.unlock()
        defer {
            condition.lock()
            used -= bytes
            condition.broadcast()
            condition.unlock()
        }
        return try work()
    }

    /// For work that waits elsewhere than on a thread: whether there was room, which has to be given back.
    func take(_ bytes: Int) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard used == 0 || used + min(bytes, limit) <= limit else { return false }
        used += min(bytes, limit)
        return true
    }

    func give(_ bytes: Int) {
        condition.lock()
        used -= min(bytes, limit)
        condition.broadcast()
        condition.unlock()
    }

    /// For work that nothing else may go on beside.
    func withAll<Result>(_ work: () throws -> Result) throws -> Result { try with(limit, work) }

    /// Nobody gets anything any more; what is going on goes on.
    func close() {
        condition.lock()
        isClosed = true
        condition.broadcast()
        condition.unlock()
    }
}
