import FormatChefCore
import Foundation

/// Where the app keeps its things: `~/Library/Application Support/com.dangkhoabach.formatchef/`.
/// A Debug build has the identifier `….debug`, so its settings are never those of the installed app.
enum AppPaths {
    /// True while the app is the unit tests' host: it launches like the real app, so it must not touch the user's settings.
    static let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// `-dataFolder <path>` lets a Debug build run on settings of its own, for trying things and for pictures.
    static let support: URL = {
        let folder: URL
        if isTestHost {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChefTestHost-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        } else if let other = debugFolder {
            folder = other
        } else {
            folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.dangkhoabach.formatchef", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private static var debugFolder: URL? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "dataFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        nil
        #endif
    }

    static let settings = support.appendingPathComponent("settings.json")
    static let presets = support.appendingPathComponent("presets.json")
    /// What the list still had to do when the app quit.
    static let queue = support.appendingPathComponent("queue.json")
    /// Which pictures the films in the list are made from.
    static let sequences = support.appendingPathComponent("Sequences", isDirectory: true)
    static let watchedFolders = support.appendingPathComponent("watched-folders.json")
    /// The unfinished files being written, so that they can be removed after a crash.
    static let temporaryFiles = support.appendingPathComponent("temporary-files.json")

    /// ffmpeg and ffprobe, inside the app.
    static let tools = MediaTools(folder: Bundle.main.resourceURL!.appendingPathComponent("bin", isDirectory: true))
}
