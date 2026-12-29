import Foundation
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// What taking pictures out of a film may cost, measured on a Mac with nothing else to do; `PERFORMANCE` names a folder the films are kept in.
@Suite(.serialized, .enabled(if: tools.arePresent && ProcessInfo.processInfo.environment["PERFORMANCE"] != nil))
struct FramesPerformanceTests {
    private static let kept = ProcessInfo.processInfo.environment["PERFORMANCE"].map { URL(fileURLWithPath: $0) }

    /// What the ffmpeg this process started has written, looked at two hundred times a second.
    private final class Written: @unchecked Sendable {
        private let lock = NSLock()
        private var most: (asked: Int64, onDisk: Int64) = (0, 0), isOver = false

        init() {
            Thread.detachNewThread { [self] in
                while !lock.withLock({ isOver }) {
                    var children = [pid_t](repeating: 0, count: 64)
                    let count = Int(proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
                    for child in children.prefix(max(0, count)) {
                        var info = rusage_info_v4()
                        guard withUnsafeMutablePointer(to: &info, { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(child, RUSAGE_INFO_V4, $0) } }) == 0 else { continue }
                        lock.withLock { most = (max(most.asked, Int64(info.ri_logical_writes)), max(most.onDisk, Int64(info.ri_diskio_byteswritten))) }
                    }
                    usleep(5000)
                }
            }
        }

        func end() -> (asked: Int64, onDisk: Int64) { lock.withLock { isOver = true; return most } }
    }

    private func clip(_ name: String, _ size: String, rate: Int = 30, seconds: Double, source: String = "testsrc2", filter: String = "null", key: Int = 60) async throws -> URL {
        let file = Self.kept!.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: Self.kept!, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) {
            try await makeClip(file, size: size, rate: rate, seconds: seconds, video: ["-vf", filter + ",setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", "-t", "\(seconds)", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-q:v", "65", "-g", "\(key)", "-pix_fmt", "yuv420p"], audio: nil, source: source)
        }
        return file
    }

    private func converter(_ folder: Folder, _ film: URL, _ mode: FrameSettings.Mode, _ format: OutputFormat) async throws -> Converter {
        // Beside a link of its own, so that nothing is written into the folder that is kept.
        let own = folder.file(film.lastPathComponent)
        if !FileManager.default.fileExists(atPath: own.path) { try FileManager.default.copyItem(at: film, to: own) }
        let settings = ConversionSettings(format: format, frames: FrameSettings(mode: mode))
        return Converter(ConversionRequest(source: own, info: try await tools.inspect(own), settings: settings, isConfirmed: true), tools: tools, temporaryFiles: folder.temporaryFiles, onProgress: { _ in })
    }

    @Test(arguments: [(OutputFormat.jpeg, 400.0), (.png, 200), (.tiff, 100), (.webp, 0)])
    func framesPerSecond(format: OutputFormat, least: Double) async throws {
        let folder = try Folder(), film = try await clip("speed.mp4", "1920x1080", seconds: 20)
        var best = 0.0, all: [String] = []
        for _ in 0..<(format == .webp ? 1 : 3) {
            let converter = try await converter(folder, film, format == .webp ? .oneIn(4) : .every, format), written = Written(), started = Date(), result = try await converter.run()
            let speed = Double(result.pictureCount!) / Date().timeIntervalSince(started), bytes = written.end()
            all.append("\(Int(speed))/s, \(result.bytes / 1_000_000) MB, written \(String(format: "%.3f", Double(bytes.asked) / Double(result.bytes))) (on the disk so far \(String(format: "%.3f", Double(bytes.onDisk) / Double(result.bytes))))")
            #expect(Double(bytes.onDisk) <= Double(result.bytes) * 1.05 && bytes.onDisk > 0)
            // Files are written in whole pages of memory; a copy in between would come to far more.
            #expect(bytes.asked >= result.bytes * 9 / 10 && bytes.asked <= result.bytes + Int64(result.pictureCount! * 16_384))
            best = max(best, speed)
            try FileManager.default.removeItem(at: result.file)
        }
        print("PERFORMANCE \(format): \(all.joined(separator: "; "))")
        #expect(best >= least)
    }

    @Test func keyFramesOnly() async throws {
        let folder = try Folder(), film = try await clip("speed.mp4", "1920x1080", seconds: 20)
        var times: [Double] = []
        for _ in 0..<5 {
            let converter = try await converter(folder, film, .keyFrames, .jpeg), started = Date(), result = try await converter.run()
            times.append(Date().timeIntervalSince(started))
            #expect((9...12).contains(result.pictureCount!))
        }
        print("PERFORMANCE key frames: \(times.map { String(format: "%.2f", $0) }) s")
        #expect(times.min()! <= 0.2)
    }

    /// Short and long, plain and full of detail, still and moving.
    @Test(arguments: [
        ("pattern.mp4", "1920x1080", 10.0, "testsrc2", "null"), ("bars.mp4", "1280x720", 40, "smptehdbars", "null"), ("noise.mp4", "1280x720", 6, "testsrc2", "noise=alls=25:allf=t"),
        ("fractal.mp4", "1280x720", 12, "mandelbrot", "null"), ("zoom.mp4", "1920x1080", 8, "testsrc", "gblur=sigma=6,rotate=t/3"), ("changing.mp4", "1280x720", 24, "testsrc2", "noise=alls=40:allf=t:enable='gt(t,12)',gblur=sigma=12:enable='lt(t,6)'"),
    ])
    func whatIsPromised(name: String, size: String, seconds: Double, source: String, filter: String) async throws {
        let folder = try Folder()
        let film = Self.kept!.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: film.path) {
            // This source has no end of its own.
            if source == "mandelbrot" {
                try await makeClip(film, size: size, seconds: seconds, video: ["-filter_complex", "[1:v]trim=duration=\(seconds)[v]", "-map", "[v]", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-q:v", "65", "-pix_fmt", "yuv420p"], audio: nil, input: ["-f", "lavfi", "-i", "mandelbrot=size=\(size):rate=30"])
            } else { _ = try await clip(name, size, seconds: seconds, source: source, filter: filter) }
        }
        var said: [String] = []
        for (mode, format) in [(FrameSettings.Mode.every, OutputFormat.jpeg), (.oneIn(10), .png), (.perSecond(3), .tiff), (.perSecond(2), .webp)] {
            let converter = try await converter(folder, film, mode, format), started = Date(), promised = try await converter.estimatedFrames(), took = Date().timeIntervalSince(started), result = try await converter.run()
            let off = Double(promised.bytes ?? 0) / Double(result.bytes) - 1
            said.append("\(format) \(promised.files ?? -1)/\(result.pictureCount!) \(String(format: "%+.1f", off * 100))% in \(String(format: "%.1f", took)) s")
            #expect(abs(promised.files! - result.pictureCount!) <= 1 && abs(off) <= 0.2, "\(name) \(format)")
            try FileManager.default.removeItem(at: result.file)
        }
        print("PERFORMANCE promised for \(name): \(said.joined(separator: ", "))")
    }

    @Test func tenThousandFilesAreGoneSoon() throws {
        let folder = try Folder(), files = folder.temporaryFiles, made = OutputPlacement.temporaryURL(in: folder.url), picture = Data(repeating: 7, count: 200_000)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
        files.add(made)
        for number in 0..<10_000 { try picture.write(to: made.appendingPathComponent("Film-\(number).jpg")) }
        let started = Date()
        files.remove(made)
        let seconds = Date().timeIntervalSince(started)
        print("PERFORMANCE 10,000 files removed in \(String(format: "%.2f", seconds)) s")
        #expect(folder.names.isEmpty && seconds <= 5)
    }
}
