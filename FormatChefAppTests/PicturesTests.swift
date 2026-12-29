import AppKit
@testable import FormatChefCore
import Testing
@testable import FormatChef

/// Films made of pictures and pictures taken out of films, as the window asks for them.
@MainActor
@Suite(.serialized)
struct PicturesTests {
    private let folder: Folder
    private let controller: QueueController
    private var queue: ConversionQueue { controller.queue }

    init() throws {
        folder = try Folder()
        controller = QueueController(
            settings: SettingsStore(file: folder.file("settings.json")), presets: PresetStore(file: folder.file("presets.json")), temporaryFiles: folder.file("temporary.json"),
            saved: folder.file("queue.json"), sequences: folder.file("Sequences"))
    }

    private func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < end, "waited too long: \(queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func draw(_ file: String, _ arguments: String) async throws {
        let exit = try await ToolProcess(AppPaths.tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-f", "lavfi", "-i"] + arguments.split(separator: " ").map(String.init) + [folder.file(file).path]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
    }

    private func pictures(_ count: Int) async throws -> URL {
        try FileManager.default.createDirectory(at: folder.file("Harbour"), withIntermediateDirectories: true)
        try await draw("Harbour/%03d.jpg", "testsrc2=s=320x240:r=30:d=4 -frames:v \(count)")
        return folder.file("Harbour")
    }

    @Test func aFolderBecomesAFilmAndIsChosen() async throws {
        controller.makeFilm(from: [try await pictures(12)])
        let film = try #require(queue.jobs.first)
        #expect(controller.selection == [film.id])
        try await until { controller.chosen.edited.count == 1 && controller.chosen.canChange }
        #expect(film.name == "Harbour" && film.pictureCount == 12 && !controller.chosen.canMakeFilm && !controller.lacksPictures)
        controller.start()
        try await until { !queue.isWorking }
        guard case .done(let result) = film.state else { Issue.record("\(film.state)"); return }
        #expect(result.file == folder.file("Harbour.mp4").standardizedFileURL && queue.sum.finished == [film.id])
    }

    @Test func onePictureMakesNoFilm() async throws {
        controller.makeFilm(from: [try await pictures(1)])
        try await until { controller.lacksPictures }
        #expect(queue.jobs.isEmpty && controller.selection.isEmpty)
    }

    /// From rows of the list to one film in their place, and back.
    @Test func chosenPicturesBecomeOneFilmAndAreTakenApartAgain() async throws {
        controller.add([try await pictures(5)])
        try await until { queue.jobs.count == 5 && queue.sum.ready == 5 }
        #expect(!controller.chosen.canMakeFilm)
        controller.selection = Set(queue.jobs.map(\.id))
        #expect(controller.chosen.canMakeFilm && controller.chosen.edited.count == 5)
        controller.makeFilm(of: controller.selection)
        try await until { queue.jobs.count == 1 && queue.jobs[0].state == .ready }
        #expect(controller.selection == [queue.jobs[0].id] && queue.jobs[0].pictureCount == 5)
        controller.separatePictures(queue.jobs[0].id)
        try await until { queue.jobs.count == 5 && queue.sum.ready == 5 }
        #expect(controller.selection == Set(queue.jobs.map(\.id)) && queue.jobs.map(\.name) == (1...5).map { String(format: "%03d.jpg", $0) })
    }

    /// Several thousand pictures are only written once somebody has agreed, and one film after the other is asked about.
    @Test func veryManyPicturesAreAskedAboutFirst() async throws {
        for name in ["One.mov", "Two.mov"] { try await draw(name, "testsrc2=s=320x240:r=30:d=1 -c:v hevc_videotoolbox -tag:v hvc1") }
        controller.add([folder.file("One.mov"), folder.file("Two.mov")])
        try await until { queue.sum.ready == 2 }
        queue.apply(Preset.builtIn("every-frame")!, to: Set(queue.jobs.map(\.id)))
        try await until { queue.jobs.allSatisfy { $0.frames != nil } }
        #expect(controller.names(of: queue.jobs[0]).map { [$0.folder, $0.first, $0.last ?? ""] } == ["One", "One-0001.png", "One-0030.png"])
        for job in queue.jobs { job.frames = FrameEstimate(files: 216_000, bytes: 1_000_000) }

        controller.start()
        #expect(!queue.isWorking && controller.confirming === queue.jobs[0])
        controller.answer(queue.jobs[0], writes: false)
        #expect(controller.confirming == nil && queue.jobs[0].state == .ready)
        // What the window does once the sheet is gone.
        controller.askNext()
        #expect(controller.confirming === queue.jobs[1])
        controller.answer(queue.jobs[1], writes: true)
        #expect(queue.jobs[1].isActive)
        try await until { !queue.isWorking }
        guard case .done(let result) = queue.jobs[1].state else { Issue.record("\(queue.jobs[1].state)"); return }
        #expect(result.pictureCount == 30 && result.file.lastPathComponent == "Two" && queue.jobs[0].state == .ready)
        controller.askNext()
        #expect(controller.confirming == nil)
    }

    // MARK: - Words and groups

    @Test func presetsAreGroupedByWhatTheyMake() {
        #expect(Preset.builtIn.filter { PresetGroup($0) == .frames }.map(\.id) == ["every-frame", "picture-every-second", "picture-of-each-scene"])
        #expect(PresetGroup.possible(for: .video).contains(.frames) && !PresetGroup.possible(for: .image).contains(.frames) && !PresetGroup.possible(for: .audio).contains(.frames))
    }

    @Test func theListSaysWhatWillComeOfIt() async throws {
        let before = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(before, forKey: "languagePreference") }
        func says(_ english: String?, _ vietnamese: String?) {
            for (language, sentence) in [("en", english), ("vi", vietnamese)] {
                UserDefaults.standard.set(language, forKey: "languagePreference")
                #expect(Words.plan(queue.sum) == sentence)
            }
        }
        controller.add([try await pictures(2)])
        try await until { queue.sum.ready == 2 }
        says("JPEG for each of them", "Mỗi tệp thành JPEG")
        controller.remove(Set(queue.jobs.map(\.id)))
        says(nil, nil)

        controller.makeFilm(from: [folder.file("Harbour")])
        try await until { queue.sum.ready == 1 }
        says("One video from 2 pictures", "Một video từ 2 ảnh")
        try await draw("One.mov", "testsrc2=s=320x240:r=30:d=1 -c:v hevc_videotoolbox -tag:v hvc1")
        controller.add([folder.file("One.mov")])
        try await until { queue.sum.ready == 2 }
        // One of them is an ordinary film: there is nothing to say about both.
        says(nil, nil)
        queue.apply(Preset.builtIn("every-frame")!, to: [queue.jobs[1].id])
        says("One video from 2 pictures, and 30 pictures from one video", "Một video từ 2 ảnh, 30 ảnh từ một video")
        queue.apply(Preset.builtIn("picture-of-each-scene")!, to: [queue.jobs[1].id])
        says("One video from 2 pictures, and pictures from one video", "Một video từ 2 ảnh, ảnh từ một video")
    }
}
