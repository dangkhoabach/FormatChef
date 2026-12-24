import AVFoundation
import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

/// The app's queue with the ffmpeg inside the app itself, signed as it is shipped.
@MainActor
@Suite(.serialized)
struct QueueControllerTests {
    let folder: Folder
    let settings: SettingsStore
    let presets: PresetStore
    let controller: QueueController

    init() throws {
        folder = try Folder()
        settings = SettingsStore(file: folder.file("settings.json"))
        presets = PresetStore(file: folder.file("presets.json"))
        controller = QueueController(settings: settings, presets: presets, temporaryFiles: folder.file("temporary.json"))
    }

    func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < end, "waited too long: \(controller.queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Two seconds of moving colours, written by macOS.
    func makeFilm(_ name: String) async throws -> URL {
        let file = folder.file(name)
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 4), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return file
    }

    @Test func aDroppedFilmIsConvertedByTheBundledTools() async throws {
        #expect(AppPaths.tools.arePresent)
        let film = try await makeFilm("Phim.mov")
        settings.settings.presetIDs["video"] = "older-devices"
        let output = folder.file("out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        settings.settings.folder = output.path
        controller.add([film])
        try await until { controller.queue.jobs.first?.state == .ready }
        let job = controller.queue.jobs[0]
        #expect(job.presetID == "older-devices" && controller.selection == [job.id])
        controller.start()
        #expect(controller.keepsAwake)
        controller.togglePause()
        #expect(!controller.keepsAwake)
        controller.togglePause()
        try await until { !controller.queue.isWorking }
        #expect(!controller.keepsAwake)
        let result = output.appendingPathComponent("Phim.mp4")
        #expect(try await AVURLAsset(url: result).load(.isPlayable))
        controller.removeFinished()
        #expect(controller.queue.jobs.isEmpty && controller.selection.isEmpty)
    }

    @Test func aPresetThatIsGoneGivesWayToTheFirst() {
        let own = presets.add(name: "A", settings: Preset.builtIn("web")!.settings)
        controller.setPreset(own, for: .video)
        #expect(controller.preset(for: .video) == own)
        presets.remove(own.id)
        #expect(controller.preset(for: .video).id == "plays-everywhere")
    }
}
