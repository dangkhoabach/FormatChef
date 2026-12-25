import Foundation

/// How a file is recognised: the same name with another size or date is another file.
struct FileStamp: Codable, Equatable, Sendable {
    var size: Int64
    var modified: Date
}

enum FolderListing {
    /// The media files right inside the folder, by name; nil when the folder isn't there. What Finder is still copying is left out.
    static func files(in folder: URL) -> [String: FileStamp]? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        guard let found = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return nil }
        return found.reduce(into: [:]) { files, file in
            guard FileIntake.isMedia(file), let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize, size > 0, !isBeingCopied(values.creationDate) else { return }
            files[file.lastPathComponent] = FileStamp(size: Int64(size), modified: values.contentModificationDate ?? .distantPast)
        }
    }

    /// Finder dates a file it is still writing 24 January 1984, and older programs 14 February 1946.
    private static func isBeingCopied(_ created: Date?) -> Bool {
        guard let created else { return false }
        return abs(created.timeIntervalSince1970 - 443_750_400) < 86_400 || abs(created.timeIntervalSince1970 + 753_578_704) < 86_400
    }

    /// The files that are new and no longer change: they looked the same one look ago. They are known from then on.
    static func settled(_ files: [String: FileStamp], known: inout [String: FileStamp], pending: inout [String: FileStamp]) -> [String] {
        known = known.filter { files[$0.key] != nil }
        let new = files.filter { known[$0.key] != $0.value }
        let ready = new.filter { pending[$0.key] == $0.value }
        pending = new.filter { ready[$0.key] == nil }
        known.merge(ready) { $1 }
        return ready.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
