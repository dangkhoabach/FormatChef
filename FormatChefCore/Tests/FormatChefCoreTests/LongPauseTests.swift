import Foundation
import Testing
@testable import FormatChefCore

struct LongPauseTests {
    /// Frames are counted: two that are missing hardly change how long the film is.
    @Test(.enabled(if: tools.arePresent && ProcessInfo.processInfo.environment["CI"] == nil), arguments: ["plays-everywhere", "smaller"])
    func aPauseOfAMinuteLosesNoFrame(preset: String) async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mov")
        try await makeClip(clip, size: "1920x1080", seconds: 30, video: ["-c:v", "prores_videotoolbox", "-allow_sw", "1"], audio: nil)
        let frames = try await tools.packetSizes(of: clip).count
        let seen = Seen()
        let converter = Converter(ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: Preset.builtIn(preset)!.settings), tools: tools, temporaryFiles: folder.temporaryFiles) { seen.add($0.fraction) }
        let task = Task { try await converter.run() }
        while seen.all.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        converter.pause()
        let atPause = seen.all.last ?? 1
        try #require(atPause < 1)
        try await Task.sleep(for: .seconds(62))
        converter.resume()
        #expect(try await tools.packetSizes(of: try await task.value.file).count == frames)
    }

    /// When the Mac sleeps during a pause nothing lets ffmpeg go for a moment: frames are lost then, and the film is made once more.
    @Test(.enabled(if: tools.arePresent && ProcessInfo.processInfo.environment["CI"] == nil))
    func framesLostWhileTheMacSleptAreMadeUpFor() async throws {
        let folder = try Folder()
        let clip = folder.file("clip.mov")
        try await makeClip(clip, size: "1920x1080", seconds: 30, video: ["-c:v", "prores_videotoolbox", "-allow_sw", "1"], audio: nil)
        let seen = Seen()
        let converter = Converter(ConversionRequest(source: clip, info: try await tools.inspect(clip), settings: Preset.builtIn("plays-everywhere")!.settings), tools: tools, temporaryFiles: folder.temporaryFiles) { seen.add($0.fraction) }
        converter.breathInterval = 1000
        let task = Task { try await converter.run() }
        while seen.all.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        converter.pause()
        try #require(seen.all.last ?? 1 < 1)
        try await Task.sleep(for: .seconds(75))
        converter.resume()
        #expect(try await tools.packetSizes(of: try await task.value.file).count == 900)
        #expect(converter.currentLog.commands.count == 2, "nothing was lost, so this proves nothing")
    }
}
