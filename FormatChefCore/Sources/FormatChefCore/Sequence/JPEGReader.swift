import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Reads the plain kind of JPEG, the one cameras write, with the Mac's own decoder, and makes a frame of video of it without the way
/// through red, green and blue. Several times as fast as ImageIO, and it refuses files that are damaged. One for each thread.
/// Only where it has passed a trial: on Intel and in virtual machines macOS leaves the colours of Display P3 nearly as they are,
/// though it says that the decoder is there.
final class JPEGReader {
    enum Outcome {
        case drawn
        /// Damaged, or a kind the decoder doesn't know after all.
        case refused
    }

    /// What the file says about itself before its pixels start.
    struct Header: Equatable {
        var size: PixelSize
        /// Four pixels share a colour, or two.
        var sharesRows: Bool

        /// Nil for every other kind: progressive, four inks, colours at full size, red, green and blue as they are, odd sides.
        init?(_ data: Data) {
            guard let header = data.withUnsafeBytes(Self.read) else { return nil }
            self = header
        }

        private init(size: PixelSize, sharesRows: Bool) {
            self.size = size
            self.sharesRows = sharesRows
        }

        private static func read(_ bytes: UnsafeRawBufferPointer) -> Header? {
            guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
            var position = 2
            while position + 4 <= bytes.count {
                guard bytes[position] == 0xFF else { return nil }
                let mark = bytes[position + 1]
                // Any number of FF may stand before a mark.
                if mark == 0xFF { position += 1; continue }
                let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3]), start = position + 4, end = position + 2 + length
                guard length >= 2, end <= bytes.count else { return nil }
                switch mark {
                case 0xC0:
                    guard length >= 17, bytes[start] == 8, bytes[start + 5] == 3 else { return nil }
                    let size = PixelSize(Int(bytes[start + 3]) << 8 | Int(bytes[start + 4]), Int(bytes[start + 1]) << 8 | Int(bytes[start + 2]))
                    let shares = (bytes[start + 7], bytes[start + 10], bytes[start + 13]), names = (bytes[start + 6], bytes[start + 9], bytes[start + 12])
                    guard shares == (0x22, 0x11, 0x11) || shares == (0x21, 0x11, 0x11), names != (0x52, 0x47, 0x42) else { return nil }
                    guard size.width >= 16, size.height >= 16, size.width % 2 == 0, size.height % 2 == 0 else { return nil }
                    return Header(size: size, sharesRows: shares.0 == 0x22)
                // Adobe's mark: 1 is the usual coding of colours.
                case 0xEE where length >= 14 && bytes[start..<(start + 5)].elementsEqual("Adobe".utf8) && bytes[start + 11] != 1:
                    return nil
                // Another kind of JPEG, or pixels before any size.
                case 0xC1...0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF, 0xDA:
                    return nil
                default:
                    position = end
                }
            }
            return nil
        }
    }

    /// Tried once, on a picture of its own: P3 has to make a difference, and half a file has to be refused.
    static let isThere: Bool = {
        guard EncoderChip.current == .appleSilicon, let reader = JPEGReader(isTrial: true), let data = trialPicture(), let header = Header(data) else { return false }
        let shape = FrameShape(size: header.size, pixels: .nv12)
        func drawn(_ data: Data, isP3: Bool) -> [UInt8]? {
            var frame = [UInt8](repeating: 0, count: shape.bytes)
            let outcome = frame.withUnsafeMutableBytes { reader.draw(data, header, isP3: isP3, orientation: 1, at: Placement(header.size, in: shape), in: shape, to: $0.baseAddress!) }
            return outcome == .drawn ? frame : nil
        }
        guard let plain = drawn(data, isP3: false), let wide = drawn(data, isP3: true) else { return false }
        let difference = zip(plain, wide).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        // 57 where macOS changes the colours, 19 where it doesn't.
        return difference > 40 && drawn(data.prefix(data.count * 6 / 10), isP3: false) == nil
    }()

    /// Strong colours all over, so that a part that is missing is missed.
    private static func trialPicture() -> Data? {
        let size = PixelSize(320, 240), data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        for y in 0..<12 {
            for x in 0..<16 {
                context.setFillColor(CGColor(srgbRed: x % 3 == 0 ? 0.8 : 0.1, green: (x + y) % 3 == 1 ? 0.8 : 0.1, blue: y % 3 == 2 ? 0.8 : 0.1, alpha: 1))
                context.fill(CGRect(x: x * 20, y: y * 20, width: 20, height: 20))
            }
        }
        guard let image = context.makeImage(), let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }

    private let transfer: VTPixelTransferSession
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var header: Header?
    /// The picture at its own size, in the colours of video.
    private var full: CVPixelBuffer?
    /// What vImage works in: nothing is allocated for a picture like the one before.
    private let room = Room()

    private final class Room {
        var sizes: [PixelSize] = []
        var luma: [UInt8] = [], chroma: [UInt8] = []
        /// A picture lying on its side, before it is turned.
        var lying: [UInt8] = []
    }

    convenience init?() {
        guard Self.isThere else { return nil }
        self.init(isTrial: false)
    }

    private init?(isTrial: Bool) {
        var transfer: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) == 0, let transfer else { return nil }
        for (key, value) in [
            (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_sRGB),
        ] { VTSessionSetProperty(transfer, key: key, value: value) }
        self.transfer = transfer
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// `orientation` as EXIF counts: 1, or the three turns without a mirror.
    func draw(_ data: Data, _ header: Header, isP3: Bool, orientation: Int, at placement: Placement, in shape: FrameShape, to frame: UnsafeMutableRawPointer) -> Outcome {
        guard let picture = decode(data, header) else { return .refused }
        CVBufferSetAttachment(picture, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
        CVBufferSetAttachment(picture, kCVImageBufferColorPrimariesKey, isP3 ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(picture, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        guard let full, VTPixelTransferSessionTransferImage(transfer, from: picture, to: full) == 0 else { return .refused }
        CVPixelBufferLockBaseAddress(full, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(full, .readOnly) }
        return scale(full, orientation: orientation, at: placement, in: shape.size, to: frame) ? .drawn : .refused
    }

    private static let endMark: [UInt8] = [0xFF, 0xD9]

    private func decode(_ data: Data, _ header: Header) -> CVPixelBuffer? {
        if self.header != header, !prepare(header) { return nil }
        guard let session else { return nil }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, count = data.count + Self.endMark.count
        // The mark a JPEG ends with, once more. Without one at the end of a file that was cut short, a decoder that has worked before
        // reads on in what is left of the picture before, and takes the file for whole.
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block) == 0, let block,
              data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }) == 0,
              CMBlockBufferReplaceDataBytes(with: Self.endMark, blockBuffer: block, offsetIntoDestination: data.count, dataLength: Self.endMark.count) == 0,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &count, sampleBufferOut: &sample) == 0,
              let sample else { return nil }
        let result = Decoded()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, picture, _, _ in
            if status == 0 { result.picture = picture }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        // One refused picture may leave the decoder in a state of its own.
        if status != 0 || result.picture == nil { self.header = nil }
        return status == 0 ? result.picture : nil
    }

    /// Written by the decoder's thread, and read only after waiting for it.
    private final class Decoded: @unchecked Sendable { var picture: CVPixelBuffer? }

    private func prepare(_ header: Header) -> Bool {
        if let session { VTDecompressionSessionInvalidate(session) }
        (session, self.header, full) = (nil, nil, nil)
        let surface = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let pixels = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        // Never the decoder in software, which macOS falls back to without a word.
        let demands = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(header.size.width), height: Int32(header.size.height), extensions: nil, formatDescriptionOut: &format) == 0, let format,
              VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: demands, imageBufferAttributes: pixels, outputCallback: nil, decompressionSessionOut: &session) == 0,
              CVPixelBufferCreate(nil, header.size.width, header.size.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, surface, &full) == 0 else { return false }
        self.header = header
        return true
    }

    /// Lanczos on brightness and colours each by themselves: sharper than the decoder's own scaling, and without its patterns.
    private func scale(_ picture: CVPixelBuffer, orientation: Int, at placement: Placement, in frame: PixelSize, to output: UnsafeMutableRawPointer) -> Bool {
        let isLying = orientation == 6 || orientation == 8, visible = placement.visible
        let size = PixelSize(CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        let whole = isLying ? PixelSize(placement.size.height, placement.size.width) : placement.size
        let target = isLying ? PixelSize(visible.size.height, visible.size.width) : visible.size
        // The part of the picture that is seen, from the middle.
        func part(_ length: Int, _ seen: Int, _ all: Int) -> Int { seen == all ? length : max(2, min(length, Int((Double(length) * Double(seen) / Double(all) / 2).rounded()) * 2)) }
        let source = PixelSize(part(size.width, target.width, whole.width), part(size.height, target.height, whole.height))
        let left = (size.width - source.width) / 4 * 2, top = (size.height - source.height) / 4 * 2

        func plane(_ index: Int) -> vImage_Buffer {
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(picture, index), half = index + 1
            // The colours lie in pairs: half as many of them, two bytes each.
            return vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(picture, index)! + top / half * rowBytes + left, height: vImagePixelCount(source.height / half), width: vImagePixelCount(source.width / half), rowBytes: rowBytes)
        }
        var luma = plane(0), chroma = plane(1)
        let corner = output + visible.y * frame.width + visible.x, colorCorner = output + frame.pixels + visible.y / 2 * frame.width + visible.x
        var upright = vImage_Buffer(data: corner, height: vImagePixelCount(visible.size.height), width: vImagePixelCount(visible.size.width), rowBytes: frame.width)
        var uprightColors = vImage_Buffer(data: colorCorner, height: vImagePixelCount(visible.size.height / 2), width: vImagePixelCount(visible.size.width / 2), rowBytes: frame.width)

        let flags = vImage_Flags(kvImageHighQualityResampling | kvImageDoNotTile), needs = vImage_Flags(kvImageGetTempBufferSize)
        if room.sizes != [source, target, PixelSize(orientation, 0)] {
            room.lying = orientation == 1 ? [] : [UInt8](repeating: 0, count: target.pixels * 3 / 2)
            room.luma = [UInt8](repeating: 0, count: max(0, vImageScale_Planar8(&luma, &upright, nil, flags | needs)))
            room.chroma = [UInt8](repeating: 0, count: max(0, vImageScale_CbCr8(&chroma, &uprightColors, nil, flags | needs)))
            if orientation != 1 {
                var lying = vImage_Buffer(data: nil, height: vImagePixelCount(target.height), width: vImagePixelCount(target.width), rowBytes: target.width), colors = lying
                (colors.height, colors.width) = (lying.height / 2, lying.width / 2)
                room.luma = [UInt8](repeating: 0, count: max(0, vImageScale_Planar8(&luma, &lying, nil, flags | needs)))
                room.chroma = [UInt8](repeating: 0, count: max(0, vImageScale_CbCr8(&chroma, &colors, nil, flags | needs)))
            }
            room.sizes = [source, target, PixelSize(orientation, 0)]
        }

        memset(output, 16, frame.pixels)
        memset(output + frame.pixels, 128, frame.pixels / 2)
        return room.luma.withUnsafeMutableBytes { lumaRoom in
            room.chroma.withUnsafeMutableBytes { chromaRoom in
                guard orientation != 1 else {
                    return vImageScale_Planar8(&luma, &upright, lumaRoom.baseAddress, flags) == 0 && vImageScale_CbCr8(&chroma, &uprightColors, chromaRoom.baseAddress, flags) == 0
                }
                return room.lying.withUnsafeMutableBytes { bytes in
                    var lying = vImage_Buffer(data: bytes.baseAddress!, height: vImagePixelCount(target.height), width: vImagePixelCount(target.width), rowBytes: target.width)
                    var colors = vImage_Buffer(data: bytes.baseAddress! + target.pixels, height: vImagePixelCount(target.height / 2), width: vImagePixelCount(target.width / 2), rowBytes: target.width)
                    let turn = UInt8(orientation == 6 ? kRotate90DegreesClockwise : orientation == 8 ? kRotate90DegreesCounterClockwise : kRotate180DegreesClockwise), quiet = vImage_Flags(kvImageDoNotTile)
                    return vImageScale_Planar8(&luma, &lying, lumaRoom.baseAddress, flags) == 0 && vImageScale_CbCr8(&chroma, &colors, chromaRoom.baseAddress, flags) == 0
                        && vImageRotate90_Planar8(&lying, &upright, turn, 0, quiet) == 0 && vImageRotate90_Planar16U(&colors, &uprightColors, turn, 0, quiet) == 0
                }
            }
        }
    }
}
