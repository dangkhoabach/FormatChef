import Foundation

/// Which pictures a sequence is made of. Written once when they are chosen and never changed: another order, or the raw files
/// in place of the others, is only another way to read it.
public struct SequenceList: Hashable, Codable, Sendable {
    struct Entry: Hashable, Codable, Sendable {
        /// From the folder all of them are in.
        var path: String
        /// Of the raw file with the same name.
        var raw: String?
        /// As the camera writes it, "2026:12:29 08:30:00.25", which sorts as it is.
        var taken: String?
    }

    var folder: URL
    /// In the order of their names.
    var entries: [Entry]

    /// The files in the order they go into the film.
    public func files(_ settings: SequenceSettings) -> [URL] {
        // Those taken at the same moment stay in the order of their names; so do all of them when one doesn't say.
        let isByDate = settings.order == .dateTaken && entries.allSatisfy { $0.taken != nil }
        let ordered = isByDate ? entries.enumerated().sorted { ($0.element.taken!, $0.offset) < ($1.element.taken!, $1.offset) }.map(\.element) : entries
        return ordered.map { folder.appendingPathComponent(settings.usesRaw ? $0.raw ?? $0.path : $0.path) }
    }
}

/// The folder the lists are kept in, one file for each sequence of the queue.
public struct SequenceLists: Sendable {
    let folder: URL

    public init(folder: URL) { self.folder = folder }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    public func write(_ list: SequenceList, for id: UUID) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: file(id), options: .atomic)
    }

    public func read(_ id: UUID) -> SequenceList? {
        (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode(SequenceList.self, from: $0) }
    }

    func has(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    func remove(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }

    /// Takes away the lists nobody needs any more, and nothing but lists.
    public func keepOnly(_ ids: Set<UUID>) {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !ids.contains(id) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
