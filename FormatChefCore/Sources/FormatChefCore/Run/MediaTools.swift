import CoreGraphics
import Foundation
import ImageIO

/// The bundled programs, and the questions asked of them.
public struct MediaTools: Sendable {
    public var ffmpeg: URL
    public var ffprobe: URL
    /// Write JPEG XL, and give back the JPEG packed into one.
    public var cjxl: URL
    public var djxl: URL

    public init(folder: URL) {
        ffmpeg = folder.appendingPathComponent("ffmpeg")
        ffprobe = folder.appendingPathComponent("ffprobe")
        cjxl = folder.appendingPathComponent("cjxl")
        djxl = folder.appendingPathComponent("djxl")
    }

    public var arePresent: Bool {
        [ffmpeg, ffprobe, cjxl, djxl].allSatisfy { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Ends the encoders of a FormatChef that crashed or was killed: nobody waits for what they write any more.
    /// Only these very programs, and only when the process that started it is gone.
    public func endOrphans() {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        let own = [ffmpeg, cjxl, djxl].map { $0.resolvingSymlinksInPath().path }
        for pid in pids.prefix(max(0, count)) {
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_ppid == 1 else { continue }
            var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let length = Int(proc_pidpath(pid, &path, UInt32(path.count)))
            guard length > 0, own.contains(URL(fileURLWithPath: String(decoding: path.prefix(length), as: UTF8.self)).resolvingSymlinksInPath().path) else { continue }
            kill(pid, SIGKILL)
        }
    }

    /// Files that only name other files. ffmpeg is built without the readers for most of them; this gives the clearer answer.
    static let pointers: Set<String> = ["m3u", "m3u8", "pls", "ffconcat", "concat", "sdp", "mpd", "cue", "strm", "asx", "ram"]
    /// What ffmpeg reads out of plain text files.
    static let textCodecs: Set<String> = ["ansi", "bintext", "xbin", "idf"]

    /// Reads what a file is. Pictures are read by ImageIO, everything else, moving pictures too, by ffprobe.
    public func inspect(_ file: URL) async throws -> MediaInfo {
        guard FileManager.default.fileExists(atPath: file.path) else { throw ConversionFailure.sourceMissing }
        guard !Self.pointers.contains(file.pathExtension.lowercased()) else { throw ConversionFailure.pointsAtOtherFiles }
        if Self.isDrawing(file) { return try await inspectDrawing(file) }
        if let picture = ImageConverter.inspect(file) { return picture }
        guard arePresent else { throw ConversionFailure.toolMissing }
        let info = try await probe(file)
        guard !Self.textCodecs.contains(info.video?.codec ?? "") else { throw ConversionFailure.unreadable }
        return info
    }

    /// What ffprobe says about the file.
    func probe(_ file: URL) async throws -> MediaInfo {
        let json = try await output(ffprobe, ["-v", "error", "-protocol_whitelist", "file,pipe,fd", "-print_format", "json", "-show_format", "-show_streams", file.path])
        return try ProbeParser.parse(Data(json.joined(separator: "\n").utf8), fileExtension: file.pathExtension)
    }

    /// The key frame a cut without encoding would really start at: the last one at or before `time`, in seconds from the start of the file.
    public func keyFrame(before time: Double, in file: URL, info: MediaInfo) async throws -> Double {
        guard let video = info.video, time > 0 else { return 0 }
        // Key frames are seldom more than 10 seconds apart; the whole way back only when they are.
        for reach in [15.0, 120, .infinity] {
            let from = max(0, time - reach)
            let lines = try await output(ffprobe, [
                "-v", "error", "-protocol_whitelist", "file,pipe,fd", "-select_streams", String(video.index),
                "-read_intervals", "\(CommandPlanner.seconds(from + info.startTime))%\(CommandPlanner.seconds(time + info.startTime + 0.001))",
                "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", file.path,
            ])
            let keys = lines.compactMap { line -> Double? in
                let fields = line.split(separator: ",")
                guard fields.count >= 2, fields[1].hasPrefix("K"), let time = Double(fields[0]) else { return nil }
                return time - info.startTime
            }
            if let last = keys.filter({ $0 <= time + 0.0005 }).max() { return max(0, last) }
            if from == 0 { break }
        }
        return 0
    }

    /// Bytes of each picture in the file, in the order written.
    func packetSizes(of file: URL) async throws -> [Int] { try await packetSizes("v:0", file) }
    func packetSizes(ofSound file: URL) async throws -> [Int] { try await packetSizes("a:0", file) }

    private func packetSizes(_ stream: String, _ file: URL) async throws -> [Int] {
        try await output(ffprobe, ["-v", "error", "-protocol_whitelist", "file,pipe,fd", "-select_streams", stream, "-show_entries", "packet=size", "-of", "csv=p=0", file.path])
            .compactMap { Int($0.prefix { $0.isNumber }) }
    }

    /// Pictures from the file at those seconds, for the strip above the cut and the queue. A moment without a picture is left out.
    public func frames(of file: URL, info: MediaInfo, at times: [Double], height: Int) async -> [(time: Double, image: CGImage)] {
        guard let video = info.video else { return [] }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChef-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // JPEG has no label for its colours: they are always BT.601.
        let filters = CommandPlanner.colors(of: video) + ["scale=-2:\(height):out_color_matrix=bt601:out_range=pc:flags=bicubic+accurate_rnd", "format=yuvj420p"]
        var frames: [(Double, CGImage)] = []
        for (number, time) in times.enumerated() {
            guard !Task.isCancelled else { break }
            let picture = folder.appendingPathComponent("\(number).jpg")
            // A single seek and one frame: far quicker than decoding up to it, which is all there is for a file that can't be searched.
            let seek = ["-ss", CommandPlanner.seconds(time)]
            _ = try? await ToolProcess(ffmpeg, arguments: ["-nostdin", "-hide_banner", "-v", "error", "-y"] + (info.canBeSearched ? seek : []) + [
                "-protocol_whitelist", "file,pipe,fd", "-i", file.path] + (info.canBeSearched ? [] : seek) + ["-map", "0:\(video.index)", "-frames:v", "1", "-vf", filters.joined(separator: ","), "-c:v", "mjpeg", "-q:v", "4", "-f", "image2", "-update", "1", picture.path,
            ]).run()
            guard let source = CGImageSourceCreateWithURL(picture as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { continue }
            frames.append((time, image))
        }
        return frames
    }

    /// Whether part of a JPEG or PNG is missing or was written over. macOS makes up for it with grey and says nothing, so ffmpeg reads it
    /// as well and is told to give up at the first mistake. Other kinds macOS either refuses or leaves empty, which `ImageConverter` sees.
    func isDamaged(_ picture: URL, format: String) async -> Bool {
        let readers = ["JPEG": "jpeg_pipe", "PNG": "png_pipe"]
        guard let reader = readers[format], arePresent else { return false }
        let arguments = ["-nostdin", "-v", "error", "-xerror", "-err_detect", "explode+crccheck+bitstream+buffer", "-protocol_whitelist", "file,pipe,fd", "-f", reader, "-i", picture.path, "-map", "0:v", "-f", "null", "-"]
        guard let exit = try? await ToolProcess(ffmpeg, arguments: arguments).run(), !exit.succeeded, !Task.isCancelled else { return false }
        // A kind it can't read is no proof of anything.
        return !exit.errorLines.contains { $0.contains(/not (yet )?(supported|implemented)|unsupported|cannot determine format/.ignoresCase()) }
    }

    /// The same for a thread that has nothing else to do meanwhile.
    @Sendable func isDamagedJPEG(_ picture: URL) -> Bool {
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        Task.detached {
            answer.value = await isDamaged(picture, format: "JPEG")
            done.signal()
        }
        done.wait()
        return answer.value
    }

    /// Read only after waiting for it.
    private final class Answer: @unchecked Sendable { var value = false }

    /// How many of the frames the film keeps whole lie in those parts of it, counted from its start.
    func keyFrameCount(of file: URL, _ info: MediaInfo, in parts: [Range<Double>]?) async throws -> Int {
        try await output(ffprobe, [
            "-v", "error", "-protocol_whitelist", "file,pipe,fd", "-select_streams", info.video.map { String($0.index) } ?? "v:0", "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", file.path,
        ]).count { line in
            let values = line.split(separator: ",")
            guard values.count > 1, values[1].contains("K") else { return false }
            guard let parts, let second = Double(values[0]) else { return true }
            return parts.contains { $0.contains(second - info.startTime) }
        }
    }

    /// How many frames the film in the file has.
    func frameCount(of file: URL, stream: Int? = nil) async throws -> Int {
        let common = ["-v", "error", "-protocol_whitelist", "file,pipe,fd", "-select_streams", stream.map(String.init) ?? "v:0", "-of", "csv=p=0"]
        // MP4 and MOV say so themselves; elsewhere they are counted.
        if let count = try await output(ffprobe, common + ["-show_entries", "stream=nb_frames", file.path]).first.flatMap({ Int($0) }) { return count }
        return try await output(ffprobe, common + ["-count_packets", "-show_entries", "stream=nb_read_packets", file.path]).first.flatMap { Int($0) } ?? 0
    }

    private func output(_ tool: URL, _ arguments: [String]) async throws -> [String] {
        let lines = Lines()
        let exit = try await ToolProcess(tool, arguments: arguments) { lines.append($0) }.run()
        if Task.isCancelled { throw ConversionFailure.cancelled }
        guard exit.succeeded else { throw ConversionFailure.unreadable }
        return lines.all
    }
}

/// Lines gathered from a process's own queue.
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
