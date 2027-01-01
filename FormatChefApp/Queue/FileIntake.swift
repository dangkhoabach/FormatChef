import Foundation
import UniformTypeIdentifiers

/// Turns what was dropped into the files to convert: folders are opened, and what isn't media is left out of them.
enum FileIntake {
    /// Extensions macOS has no type for, or not one that says "film" or "sound".
    private static let known: Set<String> = [
        "mkv", "mka", "webm", "flv", "f4v", "avi", "wmv", "asf", "vob", "ogv", "ogg", "oga", "opus", "rm", "rmvb", "mts", "m2ts", "ts", "mxf",
        "divx", "wma", "ape", "wv", "tta", "dts", "ac3", "eac3", "mpc", "amr", "spx", "dv", "3gp", "3g2", "avif", "webp", "heic", "jxl", "flac",
        "svg", "svgz", "qoi", "pcx", "dpx", "xbm", "xpm", "jls", "ppm", "pgm", "pbm", "mjpeg", "ogm", "ogx", "aifc", "caf", "m4r", "m4b",
    ]

    /// A file dropped by itself is always taken, so that the list can say what is wrong with it.
    static func files(from dropped: [URL]) -> [URL] {
        dropped.flatMap { url -> [URL] in isFolder(url) ? contents(of: url) : [url] }
    }

    static func isMedia(_ url: URL) -> Bool {
        let fileExtension = url.pathExtension.lowercased()
        if known.contains(fileExtension) { return true }
        guard let type = UTType(filenameExtension: fileExtension) else { return false }
        // PDFs and playlists are of those types too.
        return (type.conforms(to: .audiovisualContent) && !type.conforms(to: .playlist)) || (type.conforms(to: .image) && !type.conforms(to: .pdf))
    }

    private static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    private static func contents(of folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        return walk.compactMap { $0 as? URL }
            .filter { isMedia($0) && (try? $0.resourceValues(forKeys: Set(keys)))?.isRegularFile == true }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
