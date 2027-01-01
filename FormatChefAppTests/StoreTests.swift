import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

/// A folder of its own for one test, gone afterwards.
final class Folder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChefAppTests-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    @discardableResult
    func write(_ name: String, _ text: String = "x") throws -> URL {
        let file = file(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }
}

@MainActor
struct SettingsStoreTests {
    @Test func whatIsChosenIsThereAtTheNextStart() throws {
        let folder = try Folder()
        let store = SettingsStore(file: folder.file("settings.json"))
        store.settings.presetIDs["video"] = "smaller"
        store.settings.folder = folder.url.path
        store.settings.notifies = true
        store.settings.nameTemplate = "{date} {name}"
        let next = SettingsStore(file: folder.file("settings.json"))
        #expect(next.settings == store.settings && next.folder?.path == folder.url.path && !next.saveFailed)
    }

    @Test func aFileFromAnotherVersionKeepsWhatCanBeRead() throws {
        let folder = try Folder()
        let file = try folder.write("settings.json", #"{"version":7,"notifies":"often","presetIDs":{"audio":"flac"},"new":[1]}"#)
        #expect(SettingsStore(file: file).settings.presetIDs == ["audio": "flac"])
        #expect(!SettingsStore(file: file).settings.notifies)
    }

    @Test func aFolderThatIsGoneIsNotUsed() throws {
        let folder = try Folder()
        let store = SettingsStore(file: folder.file("settings.json"))
        store.settings.folder = "/Volumes/Taken out/Films"
        #expect(store.folder == nil && store.settings.folder != nil)
    }
}

@MainActor
struct PresetStoreTests {
    let settings = Preset.builtIn("smaller")!.settings

    @Test func ownPresetsAreKeptRenamedAndRemoved() throws {
        let folder = try Folder()
        let store = PresetStore(file: folder.file("presets.json"))
        let first = store.add(name: "Gửi mẹ", settings: settings), second = store.add(name: "Gửi mẹ", settings: settings)
        #expect(second.name == "Gửi mẹ 2")
        store.rename(first.id, to: "  Gửi ba ")
        store.rename(second.id, to: "   ")
        #expect(PresetStore(file: folder.file("presets.json")).own.map(\.name) == ["Gửi ba", "Gửi mẹ 2"])
        store.remove(first.id)
        #expect(PresetStore(file: folder.file("presets.json")).own == [second])
        #expect(store.preset(second.id) == second && store.preset("gif")?.id == "gif" && store.preset("gone") == nil)
    }

    @Test func presetsTravelInAFile() throws {
        let folder = try Folder()
        let store = PresetStore(file: folder.file("presets.json")), other = PresetStore(file: folder.file("other.json"))
        let preset = store.add(name: "A", settings: settings)
        try store.export(store.own, to: folder.file("out.json"))
        #expect(try other.importPresets(from: folder.file("out.json")) == 1)
        #expect(other.own[0].name == "A" && other.own[0].id != preset.id)
        #expect(try other.importPresets(from: folder.file("out.json")) == 0)
        #expect(throws: PresetFile.ReadError.notPresets) { try other.importPresets(from: folder.write("x.json")) }
    }

    @Test func aFileThatCannotBeReadIsNotWrittenOver() throws {
        let folder = try Folder()
        let file = try folder.write("presets.json", #"{"version":9,"presets":[]}"#)
        let store = PresetStore(file: file)
        store.add(name: "A", settings: settings)
        #expect(store.isLocked)
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"version":9,"presets":[]}"#)
    }
}

struct FileIntakeTests {
    @Test func foldersAreOpenedAndOnlyMediaIsTaken() throws {
        let folder = try Folder()
        for name in ["b 10.mkv", "b 2.mkv", "deep/er/c.HEIC", "deep/song.opus", "e.jxl", "notes.txt", "list.m3u8", "drawing.svg", "paper.pdf", ".hidden.mp4", "Some.app/Contents/film.mp4"] { try folder.write(name) }
        let names = FileIntake.files(from: [folder.url]).map(\.lastPathComponent)
        #expect(names == ["b 2.mkv", "b 10.mkv", "c.HEIC", "song.opus", "drawing.svg", "e.jxl"])
        // By itself anything is taken: the list says what is wrong with it.
        #expect(FileIntake.files(from: [folder.file("notes.txt")]).count == 1)
    }
}
