import CoreGraphics
import Foundation
import ImageIO

/// Pictures macOS can't read by itself: drawings, and kinds that only ffmpeg knows. They become a PNG first, and go on as any other.
extension MediaTools {
    /// A drawing says how large it is in units of its own; many icons say 24 by 24. Without a size asked for it is drawn at least this large.
    static let leastDrawnSide = 1024.0

    static func isDrawing(_ file: URL) -> Bool { ["svg", "svgz"].contains(file.pathExtension.lowercased()) }

    func inspectDrawing(_ file: URL) async throws -> MediaInfo {
        let own = try await SVGRenderer.shared.size(of: file), scale = max(1, Self.leastDrawnSide / Double(own.longSide))
        let size = PixelSize(max(1, Int((Double(own.width) * scale).rounded())), max(1, Int((Double(own.height) * scale).rounded())))
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? nil
        var info = MediaInfo(kind: .image, formatName: "SVG", fileSize: bytes ?? 0, imageSize: size)
        info.isDrawing = true
        return info
    }

    /// A file ImageIO reads: the picture itself, or a PNG of it in that folder. `longSide` is how large a drawing is needed.
    func readable(_ file: URL, _ info: MediaInfo, longSide: Int? = nil, in folder: URL) async throws -> URL {
        let png = folder.appendingPathComponent("readable.png")
        if info.isDrawing == true, let size = info.imageSize {
            let wanted = ImageConverter.outputSize(of: size, resize: longSide.map { .longSide($0) } ?? .original, enlarges: true)
            try ImageConverter.write(try await SVGRenderer.shared.png(of: file, size: wanted), to: png)
            return png
        }
        guard info.needsDecoding == true else { return file }
        let arguments = ["-nostdin", "-v", "error", "-y", "-protocol_whitelist", "file,pipe,fd", "-i", file.path, "-frames:v", "1", "-c:v", "png", "-f", "image2", "-update", "1", png.path]
        let exit = try await ToolProcess(ffmpeg, arguments: arguments).run()
        if Task.isCancelled { throw ConversionFailure.cancelled }
        guard exit.succeeded, FileManager.default.fileExists(atPath: png.path) else { throw ConversionFailure.unreadable }
        return png
    }

    /// A small copy of a picture, for the list.
    public func smallCopy(of file: URL, info: MediaInfo, longSide: Int) async -> CGImage? {
        guard let folder = try? Self.scratch() else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let readable = try? await readable(file, info, longSide: longSide, in: folder) else { return nil }
        return await Task.detached {
            guard let source = CGImageSourceCreateWithURL(readable as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longSide, kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }.value
    }

    /// The cover a song has in it, for the list.
    public func cover(of file: URL, info: MediaInfo) async -> CGImage? {
        guard let index = info.coverIndex, let folder = try? Self.scratch() else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appendingPathComponent("cover.png")
        let arguments = ["-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe,fd", "-i", file.path, "-map", "0:\(index)", "-frames:v", "1", "-vf", "scale='min(600,iw)':-2", "-c:v", "png", "-f", "image2", "-update", "1", png.path]
        guard let exit = try? await ToolProcess(ffmpeg, arguments: arguments).run(), exit.succeeded, let source = CGImageSourceCreateWithURL(png as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// A folder for what is only needed for a moment.
    static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChef-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A picture somebody chose, as ffmpeg can read it: for a cover a JPEG that every player shows, for a film the pixels at the size they are needed.
    func prepare(_ picture: URL, as target: URL, for size: PixelSize?) async throws {
        guard FileManager.default.fileExists(atPath: picture.path) else { throw ConversionFailure.picture(name: picture.lastPathComponent) }
        let folder = target.deletingLastPathComponent()
        do {
            let info = try await inspect(picture)
            guard info.kind == .image else { throw ConversionFailure.unreadable }
            let source = try await readable(picture, info, longSide: size?.longSide ?? 1400, in: folder)
            try await Task.detached(priority: .userInitiated) {
                if let size {
                    try ImageConverter.writeOpaque(source, to: target, longSide: size.longSide)
                } else {
                    try ImageConverter.convert(source, to: target, format: .jpeg, settings: ImageSettings(resize: .longSide(1400), quality: 90, keepsMetadata: false))
                }
            }.value
        } catch ConversionFailure.unreadable {
            throw ConversionFailure.picture(name: picture.lastPathComponent)
        }
    }
}
