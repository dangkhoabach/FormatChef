import CoreServices
import Foundation

/// Calls back on the main queue when something right inside one of the folders changes, about two seconds after, once for
/// the changes of those seconds. FSEvents: nothing runs while nothing changes.
/// Unchecked: nothing changes after init, and the stream calls back on the main queue only.
final class FolderWatcher: @unchecked Sendable {
    private let onChange: @MainActor () -> Void
    private var stream: FSEventStreamRef?

    init?(paths: [String], onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange() }
        }
        // The root as well: a folder that is moved away or comes back.
        guard !paths.isEmpty, let stream = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
