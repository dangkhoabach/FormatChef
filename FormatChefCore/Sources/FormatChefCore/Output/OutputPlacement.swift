import Foundation

/// Names new files and puts them in place without ever touching a file that is already there.
public enum OutputPlacement {
    /// "Film.mp4", then "Film 2.mp4", "Film 3.mp4"…
    public static func candidate(_ number: Int, base: String, fileExtension: String) -> String {
        number <= 1 ? "\(base).\(fileExtension)" : "\(base) \(number).\(fileExtension)"
    }

    /// The name the result would get now, to show before converting.
    public static func freeURL(base: String, fileExtension: String, folder: URL) -> URL {
        var number = 1
        while true {
            let url = folder.appendingPathComponent(candidate(number, base: base, fileExtension: fileExtension))
            if !exists(url) { return url }
            number += 1
        }
    }

    public static func temporaryURL(in folder: URL) -> URL {
        folder.appendingPathComponent(".formatchef-\(UUID().uuidString.lowercased()).partial")
    }

    static func isTemporary(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(".formatchef-"), name.hasSuffix(".partial") else { return false }
        return UUID(uuidString: String(name.dropFirst(12).dropLast(8))) != nil
    }

    /// Gives the finished file its name. A name taken since it was chosen moves on to the next number.
    public static func place(_ temporary: URL, base: String, fileExtension: String, folder: URL) throws -> URL {
        var number = 1
        while true {
            let target = folder.appendingPathComponent(candidate(number, base: base, fileExtension: fileExtension))
            switch moveWithoutReplacing(temporary, to: target) {
            case 0: return target
            case EEXIST: number += 1
            case ENOSPC, EDQUOT: throw ConversionFailure.diskFull
            default: throw ConversionFailure.cannotWrite(folder: folder.path)
            }
        }
    }

    /// 0, or the error number.
    private static func moveWithoutReplacing(_ source: URL, to target: URL) -> Int32 {
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return 0 }
        guard errno == ENOTSUP || errno == EINVAL else { return errno }
        // Some disks and network shares can't do both in one step: an empty file of our own holds the name meanwhile.
        let holder = open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard holder >= 0 else { return errno }
        close(holder)
        if rename(source.path, target.path) == 0 { return 0 }
        let error = errno
        unlink(target.path)
        return error
    }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}

/// The unfinished files, written down so that what a crash or a power cut leaves can be removed at the next launch.
/// Only files on the list, and only by the names FormatChef gives them, are ever removed.
public final class TemporaryFiles: @unchecked Sendable {
    private let list: URL
    private let lock = NSLock()
    private var paths: Set<String>

    public init(list: URL) {
        self.list = list
        paths = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: list))) ?? []
    }

    func add(_ url: URL) { change { $0.insert(url.path) } }

    /// Deletes the file if it is still there, and forgets it.
    func remove(_ url: URL) {
        unlink(url.path)
        change { $0.remove(url.path) }
    }

    /// For the launch, before anything runs.
    public func removeLeftovers() {
        let left = lock.withLock { paths }
        for path in left where OutputPlacement.isTemporary(URL(fileURLWithPath: path)) { unlink(path) }
        change { $0 = [] }
    }

    private func change(_ body: (inout Set<String>) -> Void) {
        lock.withLock {
            body(&paths)
            try? FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(paths).write(to: list, options: .atomic)
        }
    }
}
