import Foundation
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// What a film made of many pictures may take, measured on a Mac with nothing else to do. `PERFORMANCE` names a folder for the pictures;
/// `drawsPictures` fills it once. `FILM` names one film, such as "jpeg 1000 2160": alone in its process, so that the memory counted is its own.
@Suite(.serialized, .enabled(if: tools.arePresent && ProcessInfo.processInfo.environment["PERFORMANCE"] != nil))
struct SequencePerformanceTests {
    static let folder = ProcessInfo.processInfo.environment["PERFORMANCE"].map { URL(fileURLWithPath: $0) }
    static let camera = PixelSize(4000, 3000), screen = PixelSize(1920, 1080)
    static let sets: [(name: String, size: PixelSize, type: UTType, count: Int)] = [
        ("camera", camera, .jpeg, 100), ("camera", camera, .png, 24), ("camera", camera, .heic, 24), ("camera", camera, .tiff, 24), ("screen", screen, .png, 120),
    ]

    /// The most this process and the ffmpeg it started take together, looked at ten times a second.
    final class Memory: @unchecked Sendable {
        private let lock = NSLock()
        private var most = 0, isOver = false

        static var now: Int {
            var children = [pid_t](repeating: 0, count: 64)
            let count = Int(proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
            return ([getpid()] + children.prefix(max(0, count))).reduce(0) { $0 + footprint($1) }
        }

        private static func footprint(_ pid: pid_t) -> Int {
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
            return status == 0 ? Int(info.ri_phys_footprint) : 0
        }

        init() {
            Thread.detachNewThread { [self] in
                while !lock.withLock({ isOver }) {
                    let now = Self.now
                    lock.withLock { most = max(most, now) }
                    usleep(100_000)
                }
            }
        }

        func end() -> Int { lock.withLock { isOver = true; return most / 1_000_000 } }
    }

    private static func files(_ name: String, _ kind: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder!, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(name + " ") && $0.pathExtension == kind }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    @Test func drawsPictures() throws {
        try FileManager.default.createDirectory(at: Self.folder!, withIntermediateDirectories: true)
        for set in Self.sets {
            let files = (0..<set.count).map { Self.folder!.appendingPathComponent("\(set.name) \($0).\(set.type.preferredFilenameExtension!)") }
            DispatchQueue.concurrentPerform(iterations: files.count) { number in
                guard !FileManager.default.fileExists(atPath: files[number].path) else { return }
                autoreleasepool { try? Drawn.data(Drawn.photo(number, set.size), set.type.identifier, quality: 0.8).write(to: files[number]) }
            }
            #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        }
    }

    private func film(_ folder: Folder, _ files: [URL], count: Int, _ size: PixelSize, _ video: VideoSettings, onProgress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }) -> Converter {
        let span = PictureSequence.Span(first: "", last: "", size: size)
        let pictures = PictureSequence(id: UUID(), source: files[0], cover: files[0], name: "Film", count: count, bytes: 0, rawBytes: 0, byName: span, undated: count, shapes: [:], missing: .init(), unreadable: .init(), rawCount: 0, otherFiles: 0)
        var options = FileOptions()
        options.sequence = SequenceOptions(pictures: pictures)
        let settings = ConversionSettings(format: video.codec == .proRes ? .mov : .mp4, video: video)
        return Converter(ConversionRequest(source: pictures.source, info: .sequence(options.sequence!), settings: settings, options: options, pictures: (0..<count).map { files[$0 % files.count] }), tools: tools, temporaryFiles: folder.temporaryFiles, onProgress: onProgress)
    }

    private func measure(_ name: String, _ converter: Converter) async throws -> (seconds: Double, megabytes: Int) {
        let before = Memory.now / 1_000_000, memory = Memory(), started = Date()
        let result = try await converter.run()
        let seconds = Date().timeIntervalSince(started), megabytes = memory.end()
        print("PERFORMANCE \(name): \(String(format: "%.1f", seconds)) s, \(megabytes) MB (\(before) before), \(result.bytes / 1_000_000) MB written")
        try FileManager.default.removeItem(at: result.file)
        return (seconds, megabytes)
    }

    /// Kind, how many, and the short side of the film; raw files put into the folder as "camera 0.raf" can be named too. The same few pictures come over and over: how many there are must make no difference.
    static let films = ProcessInfo.processInfo.environment["FILM"].map { [$0] } ?? [2160, 1080].flatMap { side in
        ["jpeg 100", "jpeg 1000", "jpeg 10000", "png 96", "heic 96", "tiff 96"].map { "\($0) \(side)" }
    }

    @Test(arguments: films)
    func film(_ name: String) async throws {
        let words = name.split(separator: " ").map(String.init), count = try #require(Int(words[1])), side = try #require(Int(words[2]))
        let folder = try Folder(), files = try Self.files("camera", words[0]), size = try #require(files.first.flatMap(ImageConverter.inspect)?.imageSize)
        let (seconds, megabytes) = try await measure(name, film(folder, files, count: count, size, VideoSettings(codec: .hevc, maxShortSide: side)))
        #expect(megabytes <= (side == 2160 ? 1200 : 600))
        if words[0] == "jpeg" { #expect(seconds <= (side == 2160 ? 26 : 10) * Double(count) / 1000 + 1.5) }
    }

    @Test func aShortScreenRecording() async throws {
        let folder = try Folder(), files = try Self.files("screen", "png")
        let (seconds, _) = try await measure("120 PNG to H.264", film(folder, files, count: 120, Self.screen, VideoSettings(codec: .h264)))
        #expect(seconds <= 2)
    }

    /// Paused for a minute it takes no more memory than at the start of the pause, and all pictures are there in the end.
    @Test func aPauseOfAMinute() async throws {
        let folder = try Folder(), files = try Self.files("camera", "jpeg"), seen = Seen()
        let converter = film(folder, files, count: 600, Self.camera, VideoSettings(codec: .hevc, maxShortSide: 2160)) { seen.add($0.fraction) }
        let task = Task { try await converter.run() }
        while seen.all.allSatisfy({ $0 < 0.2 }) { try await Task.sleep(for: .milliseconds(20)) }
        converter.pause()
        try await Task.sleep(for: .seconds(2))
        let before = Memory.now, done = seen.all.last
        try await Task.sleep(for: .seconds(62))
        let after = Memory.now
        print("PERFORMANCE paused at \(done ?? 0): \(before / 1_000_000) MB, a minute later \(after / 1_000_000) MB")
        #expect(Double(after) <= Double(before) * 1.05 && seen.all.last == done)
        converter.resume()
        #expect(try await tools.frameCount(of: try await task.value.file) == 600)
    }
}
