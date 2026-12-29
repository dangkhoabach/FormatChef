import AppIntents
import AVFoundation
import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

/// Real folders, watched by macOS, with short sounds put into them.
@MainActor
@Suite(.serialized)
struct WatchedFoldersTests {
    let folder: Folder
    let presets: PresetStore
    let controller: QueueController
    let inbox: URL

    init() throws {
        folder = try Folder()
        presets = PresetStore(file: folder.file("presets.json"))
        controller = QueueController(
            settings: SettingsStore(file: folder.file("settings.json")), presets: presets, temporaryFiles: folder.file("temporary.json"), saved: folder.file("queue.json"))
        inbox = folder.file("In")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    }

    private func store() -> WatchedFolders { WatchedFolders(file: folder.file("folders.json"), controller: controller, presets: presets, pause: .milliseconds(150)) }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !condition() {
            try #require(Date() < end, "waited too long for \(what): \(controller.queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A second of a tone, as a WAV file.
    private func sound(_ file: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)), buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = 44_100
        for frame in 0..<44_100 { buffer.floatChannelData![0][frame] = Float(sin(Double(frame) * 0.06)) * 0.3 }
        try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]).write(from: buffer)
    }

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: inbox.appendingPathComponent(name).path) }

    @Test func onlyNewFilesAreConverted() async throws {
        try sound(inbox.appendingPathComponent("Old.wav"))
        let store = store()
        store.start()
        try store.add(inbox)
        let id = store.folders[0].id, out = (store.folders[0].output as NSString).lastPathComponent
        store.setPreset("flac", of: id)
        try sound(inbox.appendingPathComponent("New.wav"))
        try folder.write("In/Notes.txt")
        try await until("New") { exists("\(out)/New.flac") }
        try await Task.sleep(for: .milliseconds(600))
        #expect(controller.queue.jobs.map(\.name) == ["New.wav"] && controller.queue.jobs[0].origin == .watchedFolder && !exists("\(out)/Old.flac"))

        // Turned off and on again: what came in between is left alone.
        store.setOn(false, id)
        try sound(inbox.appendingPathComponent("Between.wav"))
        try await Task.sleep(for: .milliseconds(800))
        store.setOn(true, id)
        try sound(inbox.appendingPathComponent("After.wav"))
        try await until("After") { exists("\(out)/After.flac") }
        #expect(!exists("\(out)/Between.flac"))

        // Its preset is deleted: it waits for another.
        let own = presets.add(name: "Mine", settings: Preset.builtIn("alac")!.settings)
        store.setPreset(own.id, of: id)
        presets.remove(own.id)
        #expect(store.lacksPreset(store.folders[0]))
        try sound(inbox.appendingPathComponent("Later.wav"))
        try await Task.sleep(for: .milliseconds(800))
        #expect(controller.queue.jobs.count == 2)
        store.setPreset("wav", of: id)
        try await until("Later") { exists("\(out)/Later.wav") }
        store.remove(id)
        #expect(store.folders.isEmpty)
    }

    @Test func whatCameInWhileTheAppWasClosedIsFoundAtTheNextStart() async throws {
        let first = store()
        first.start()
        try first.add(inbox)
        first.setPreset("mp3", of: first.folders[0].id)
        let out = (first.folders[0].output as NSString).lastPathComponent
        first.setOn(false, first.folders[0].id)
        first.setOn(true, first.folders[0].id)
        // Not started: only the file is written.
        let closed = try Data(contentsOf: folder.file("folders.json"))
        first.remove(first.folders[0].id)
        try closed.write(to: folder.file("folders.json"))
        try sound(inbox.appendingPathComponent("Night.wav"))
        let next = store()
        #expect(next.folders.count == 1 && next.folders[0].presetID == "mp3")
        next.start()
        try await until("Night") { exists("\(out)/Night.mp3") }
        // And only once.
        next.look()
        try await Task.sleep(for: .milliseconds(600))
        #expect(controller.queue.jobs.count == 1)
    }

    @Test func foldersThatWouldGoRoundInCirclesAreRefused() throws {
        let store = store()
        try store.add(inbox)
        #expect(throws: WatchedFolders.Refusal.alreadyWatched) { try store.add(inbox) }
        #expect(throws: WatchedFolders.Refusal.holdsNewFiles) { try store.add(URL(fileURLWithPath: store.folders[0].output)) }
        #expect(throws: WatchedFolders.Refusal.holdsNewFiles) { try store.setOutput(inbox, of: store.folders[0].id) }
        #expect(throws: WatchedFolders.Refusal.unreadable) { try store.add(folder.file("Not there")) }
        try store.setOutput(folder.url, of: store.folders[0].id)
        #expect(throws: WatchedFolders.Refusal.holdsNewFiles) { try store.add(folder.url) }
    }

    @Test func aFileCountsWhenItHasStoppedGrowing() {
        let small = FileStamp(size: 1, modified: .distantPast), large = FileStamp(size: 2, modified: .distantPast)
        var known: [String: FileStamp] = ["a": small], pending: [String: FileStamp] = [:]
        #expect(FolderListing.settled(["a": small, "b": small], known: &known, pending: &pending).isEmpty)
        #expect(FolderListing.settled(["a": small, "b": large], known: &known, pending: &pending).isEmpty)
        #expect(FolderListing.settled(["a": small, "b": large], known: &known, pending: &pending) == ["b"])
        #expect(FolderListing.settled(["a": small, "b": large], known: &known, pending: &pending).isEmpty && pending.isEmpty)
        // Written anew, or gone and back: another file.
        _ = FolderListing.settled(["a": large], known: &known, pending: &pending)
        #expect(FolderListing.settled(["a": large], known: &known, pending: &pending) == ["a"] && known.count == 1)
    }

    // MARK: - The list, and Shortcuts

    @Test func theListIsThereAgainAfterAQuit() async throws {
        try sound(folder.file("Song.wav"))
        controller.store.start()
        controller.add([folder.file("Song.wav")])
        try await until("Song") { controller.queue.jobs.first?.state == .ready }
        controller.queue.apply(Preset.builtIn("flac")!, to: Set(controller.queue.jobs.map(\.id)))
        controller.queue.changeOptions(controller.queue.jobs[0].id) { $0.cut = TimeRangeCut(start: 0.25, end: 0.75) }
        // Written by itself a second later, for a crash as well.
        try await until("the file") { (try? String(contentsOf: folder.file("queue.json"), encoding: .utf8))?.contains("0.75") == true }
        controller.store.stop()
        let next = QueueController(settings: SettingsStore(file: folder.file("settings.json")), presets: presets, temporaryFiles: folder.file("temporary.json"), saved: folder.file("queue.json"))
        next.store.start()
        try await until("the list") { next.queue.jobs.first?.state == .ready }
        #expect(next.queue.jobs[0].presetID == "flac" && next.queue.jobs[0].options.cut?.end == 0.75 && !next.queue.isWorking)
        // Quitting writes it down in any case, also when that went wrong before.
        try FileManager.default.removeItem(at: folder.file("queue.json"))
        next.start()
        try await until("the end") { !next.queue.isWorking }
        next.store.stop()
        let written = try String(contentsOf: folder.file("queue.json"), encoding: .utf8)
        #expect(next.queue.unfinished.isEmpty && written.contains(#""jobs":[]"#))
    }

    @Test func shortcutsGetsTheNewFilesInOrder() async throws {
        let names = ["b.wav", "a.wav"]
        for name in names { try sound(folder.file(name)) }
        let out = folder.file("Out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let results = try await controller.results(of: names.map(folder.file), preset: Preset.builtIn("mp3"), in: out)
        #expect(results.map(\.lastPathComponent) == ["b.mp3", "a.mp3"] && results.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(controller.queue.jobs.isEmpty)
        // One that can't be converted is named, in words.
        try folder.write("c.wav", "nothing")
        await #expect(throws: IntentFailure.self) { try await controller.results(of: [folder.file("c.wav")], preset: nil, in: out) }
        await #expect(throws: IntentFailure.self) { try await controller.results(of: [folder.file("a.wav")], preset: Preset.builtIn("jpeg"), in: out) }
        #expect(controller.queue.jobs.isEmpty)
    }

    @Test func theShortcutsActionTakesFilesAndLooseData() async throws {
        try sound(folder.file("Song.wav"))
        var action = ConvertFilesIntent()
        action.files = [IntentFile(fileURL: folder.file("Song.wav")), IntentFile(data: try Data(contentsOf: folder.file("Song.wav")), filename: "From the web.wav")]
        action.preset = PresetEntity(Preset.builtIn("mp3")!)
        let files = try #require(try await action.perform().value)
        #expect(files.map(\.filename) == ["Song.mp3", "From the web.mp3"] && files.allSatisfy { !$0.data.isEmpty })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).contains("Song.mp3") == false)
        let found = try await PresetQuery().entities(matching: "mp3")
        #expect(found.contains { $0.id == "mp3" })
        #expect(try await PresetQuery().entities(for: ["mp3", "gone"]).map(\.id) == ["mp3"])
    }
}
