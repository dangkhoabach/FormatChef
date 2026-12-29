import Foundation
import Testing
@testable import FormatChefCore

/// The ffmpeg that scripts/build-ffmpeg.sh built; tests that need it are skipped without it.
let tools = MediaTools(folder: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../vendor/binaries").standardizedFileURL)

/// A folder of its own for one test, gone afterwards.
final class Folder: @unchecked Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChefTests-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { for url in [url, url.appendingPathExtension("lists")] { try? FileManager.default.removeItem(at: url) } }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    /// Hidden files count: the unfinished ones are hidden.
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0 != "temporary.json" }.sorted() }

    /// Outside the folder, whose files the tests count.
    var lists: SequenceLists { SequenceLists(folder: url.appendingPathExtension("lists")) }

    var temporaryFiles: TemporaryFiles { TemporaryFiles(list: file("temporary.json")) }
}

/// Draws a clip with ffmpeg's own test picture and tone, so no media file is kept with the tests.
func makeClip(
    _ file: URL, size: String = "640x360", rate: Int = 30, seconds: Double = 2, video: [String] = ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "1M", "-pix_fmt", "yuv420p"],
    audio: [String]? = ["-c:a", "aac", "-b:a", "128k"], source: String = "testsrc2", input: [String] = [], extra: [String] = []
) async throws {
    var arguments = ["-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "\(source)=size=\(size):rate=\(rate):duration=\(seconds)"]
    if audio != nil { arguments += ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=\(seconds)"] }
    arguments += input + video + (audio.map { $0 + ["-ac", "2"] } ?? []) + extra + [file.path]
    let exit = try await ToolProcess(tools.ffmpeg, arguments: arguments).run()
    try #require(exit.succeeded, "\(exit.errorLines.joined(separator: "\n"))")
}

func makeTone(_ file: URL, seconds: Double = 2, extra: [String] = []) async throws {
    let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=\(seconds)", "-ac", "2"] + extra + [file.path]).run()
    try #require(exit.succeeded, "\(exit.errorLines.joined(separator: "\n"))")
}

extension CommandPlan {
    /// The value after a switch.
    func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).map { arguments[$0 + 1] }
    }

    func values(_ name: String) -> [String] {
        arguments.indices.filter { arguments[$0] == name }.map { arguments[$0 + 1] }
    }
}

extension MediaInfo {
    static func film(
        _ codec: String = "h264", _ size: PixelSize = PixelSize(1920, 1080), frameRate: Double = 30, bitDepth: Int = 8, transfer: String? = nil,
        audio: [AudioStream] = [AudioStream(codec: "aac", bitRate: 128_000)], subtitles: [SubtitleStream] = [], duration: Double = 60
    ) -> MediaInfo {
        MediaInfo(
            kind: .video, fileSize: 60_000_000, duration: duration,
            video: VideoStream(codec: codec, size: size, frameRate: frameRate, bitDepth: bitDepth, pixelFormat: bitDepth > 8 ? "yuv420p10le" : "yuv420p", colorTransfer: transfer),
            audio: audio, subtitles: subtitles
        )
    }
}
