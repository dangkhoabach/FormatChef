import AppKit
import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

/// Choosing in the list, with real (if tiny) pictures as its files.
@MainActor
@Suite(.serialized)
struct ListTests {
    let folder: Folder
    let controller: QueueController

    init() throws {
        folder = try Folder()
        controller = QueueController(
            settings: SettingsStore(file: folder.file("settings.json")), presets: PresetStore(file: folder.file("presets.json")), temporaryFiles: folder.file("temporary.json"))
    }

    private func filled(_ count: Int) async throws -> [UUID] {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let files = (0..<count).map { folder.file("\($0).png") }
        for file in files { try png.write(to: file) }
        controller.add(files)
        let end = Date().addingTimeInterval(20)
        while controller.queue.jobs.count < count || controller.queue.jobs.contains(where: { $0.state == .reading }) {
            try #require(Date() < end)
            try await Task.sleep(for: .milliseconds(10))
        }
        return controller.queue.jobs.map(\.id)
    }

    @Test func clicksChooseAsInFinder() async throws {
        let ids = try await filled(5)
        #expect(controller.selection == [ids[0]])
        controller.click(ids[1], in: ids)
        controller.click(ids[3], in: ids, reaching: true)
        #expect(controller.selection == Set(ids[1...3]))
        // The other way round, from the same place.
        controller.click(ids[0], in: ids, reaching: true)
        #expect(controller.selection == Set(ids[0...1]))
        controller.click(ids[4], in: ids, adding: true)
        controller.click(ids[0], in: ids, adding: true)
        #expect(controller.selection == [ids[1], ids[4]])
    }

    @Test func arrowKeysStayWithinTheList() async throws {
        let ids = try await filled(3)
        #expect(controller.step(-1, in: ids) == ids[0])
        #expect(controller.step(1, in: ids) == ids[1] && controller.step(1, in: ids) == ids[2] && controller.step(1, in: ids) == ids[2])
        #expect(controller.step(1, in: []) == nil)
        // The chosen file isn't on this page.
        #expect(controller.step(1, in: [ids[0], ids[1]]) == ids[0])
    }

    @Test func aFinishedFileLetGoOverItsOwnWindowIsNotAddedAgain() async throws {
        _ = try await filled(1)
        controller.start()
        let end = Date().addingTimeInterval(20)
        while controller.queue.isWorking { try #require(Date() < end); try await Task.sleep(for: .milliseconds(10)) }
        let job = controller.queue.jobs[0]
        guard case .done(let result) = job.state else { Issue.record("not done: \(job.state)"); return }
        controller.dragged = job
        controller.add([result.file])
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.queue.jobs.count == 1)
    }

    @Test func aPresetForAllLeavesOutWhatCannotTakeIt() async throws {
        _ = try await filled(2)
        controller.applyToAll(Preset.builtIn("mp3")!)
        #expect(controller.queue.jobs.allSatisfy { $0.presetID == "jpeg" })
        controller.applyToAll(Preset.builtIn("webp")!)
        #expect(controller.queue.jobs.allSatisfy { $0.presetID == "webp" })
        // The settings beside the list follow it a moment later.
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.chosen.edited.map(\.id) == [controller.queue.jobs[0].id])
    }

    @Test func pagesShowTheirPartOfTheList() async throws {
        _ = try await filled(1)
        let job = controller.queue.jobs[0]
        let sum = controller.queue.sum
        #expect(SidebarSection.allCases.filter { $0.isQueue && $0.files(sum)?.contains(job.id) != false } == [.all])
    }
}

@MainActor
struct WordsTests {
    @Test func whatIsStillBeingWrittenIsNeverComplete() {
        #expect(Words.percent(0.999).contains("99") && Words.percent(-1).contains("0"))
    }

    @Test func settingsReadAsOneLine() {
        #expect(Words.summary(Preset.builtIn("older-devices")!.settings) == "MP4 · H.264 · 1080p · AAC")
        #expect(Words.summary(Preset.builtIn("web")!.settings) == "WebM · VP9 · 1080p · Opus")
        #expect(Words.summary(Preset.builtIn("editing")!.settings) == "MOV · ProRes 422 · PCM")
        #expect(Words.summary(Preset.builtIn("mp3")!.settings) == "MP3 · 192 kbps" && Words.summary(Preset.builtIn("flac")!.settings) == "FLAC")
    }
}
