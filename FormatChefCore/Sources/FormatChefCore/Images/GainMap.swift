import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// How much brighter than white each part of a photo gets on a screen that can: phones keep it as a small grey picture beside the photo's own pixels.
enum GainMap {
    /// What ImageIO writes one into.
    static let formats: Set<OutputFormat> = ImageConverter.macWritesAVIF ? [.jpeg, .heic, .avif] : [.jpeg, .heic]

    /// Apple's own kind, and the one of the standard.
    private static var types: [CFString] {
        if #available(macOS 15, *) { [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap] } else { [kCGImageAuxiliaryDataTypeHDRGainMap] }
    }

    /// Read from the list of what is in the file, without decoding anything.
    static func kind(in source: CGImageSource, at index: Int) -> MediaInfo.GainMap? {
        let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any], contents = file?[kCGImagePropertyFileContentsDictionary] as? [CFString: Any]
        guard let images = contents?[kCGImagePropertyImages] as? [[CFString: Any]], images.indices.contains(index) else { return nil }
        let maps = (images[index][kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []).filter { (types as [String]).contains($0[kCGImagePropertyAuxiliaryDataType] as? String ?? "") }
        guard !maps.isEmpty else { return nil }
        return maps.contains { $0[kCGImagePropertyPixelFormat] as? UInt32 == kCVPixelFormatType_OneComponent8 } ? .gray : .color
    }

    /// The maps of a picture as they fit the new one: upright, cut out the same way, and as much smaller.
    static func read(from source: CGImageSource, at index: Int, orientation: UInt32, crop: CropArea?, scale: Double) -> [(type: CFString, info: [CFString: Any])] {
        types.compactMap { type in
            guard var info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [CFString: Any], let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
                  var layout = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any], layout[kCGImagePropertyPixelFormat] as? UInt32 == kCVPixelFormatType_OneComponent8,
                  let width = layout[kCGImagePropertyWidth] as? Int, let height = layout[kCGImagePropertyHeight] as? Int, let bytesPerRow = layout[kCGImagePropertyBytesPerRow] as? Int else { return nil }
            guard orientation != 1 || crop != nil || scale < 1 else { return (type, info) }
            guard let provider = CGDataProvider(data: data as CFData),
                  let map = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  let context = drawn(map, orientation: orientation, crop: crop ?? CropArea(x: 0, y: 0, width: 1, height: 1), scale: scale), let bytes = context.data else { return nil }
            info[kCGImageAuxiliaryDataInfoData] = Data(bytes: bytes, count: context.bytesPerRow * context.height)
            layout[kCGImagePropertyWidth] = context.width
            layout[kCGImagePropertyHeight] = context.height
            layout[kCGImagePropertyBytesPerRow] = context.bytesPerRow
            info[kCGImageAuxiliaryDataInfoDataDescription] = layout
            return (type, info)
        }
    }

    private static func drawn(_ map: CGImage, orientation: UInt32, crop: CropArea, scale: Double) -> CGContext? {
        let upright = orientation >= 5 ? CGSize(width: map.height, height: map.width) : CGSize(width: map.width, height: map.height)
        let part = CGSize(width: upright.width * crop.width, height: upright.height * crop.height)
        let width = max(1, Int((part.width * scale).rounded())), height = max(1, Int((part.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: Double(width) / part.width, y: Double(height) / part.height)
        // Counted from the bottom here.
        context.translateBy(x: -upright.width * crop.x, y: -upright.height * (1 - crop.y - crop.height))
        context.concatenate(CIImage(cgImage: map).orientationTransform(forExifOrientation: Int32(orientation)))
        context.draw(map, in: CGRect(x: 0, y: 0, width: map.width, height: map.height))
        return context
    }

    /// How strong Apple's map is stands in the notes of the camera's maker, which are left out otherwise.
    static func strength(_ properties: [CFString: Any]) -> [CFString: Any] {
        guard let notes = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any] else { return [:] }
        let own = notes.filter { ["33", "48"].contains($0.key) }
        return own.isEmpty ? [:] : [kCGImagePropertyMakerAppleDictionary: own]
    }
}
