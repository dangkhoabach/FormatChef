import AppIntents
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
        for name in ["One.mov", "Two.mov"] { try await draw(name, "testsrc2=s=320x240:r=30:d=1 -c:v hevc_videotoolbox -allow_sw 1 -tag:v hvc1") }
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

    // MARK: - Without the window: Shortcuts, watched folders, Finder

    /// Of a film with 5,100 frames, which is more than anybody writes without having been asked.
    private func long(_ file: String) async throws { try await draw(file, "testsrc2=s=64x64:r=30:d=170 -c:v hevc_videotoolbox -allow_sw 1 -tag:v hvc1") }

    private func names(in folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    @Test func shortcutsGetsEachPictureOfAFilm() async throws {
        for name in ["B.mov", "A.mov"] { try await draw(name, "testsrc2=s=320x240:r=30:d=3 -c:v hevc_videotoolbox -allow_sw 1 -tag:v hvc1") }
        try await long("Long.mov")
        let out = folder.file("Out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let pictures = try await controller.results(of: [folder.file("B.mov"), folder.file("A.mov")], preset: Preset.builtIn("picture-every-second"), in: out)
        #expect(pictures.map(\.lastPathComponent) == ["B-0001.jpg", "B-0002.jpg", "B-0003.jpg", "A-0001.jpg", "A-0002.jpg", "A-0003.jpg"])
        #expect(pictures.allSatisfy { NSImage(contentsOf: $0) != nil } && queue.jobs.isEmpty)
        // Too many of them: nothing is written, and the reason says how many there would be.
        let failure = await #expect(throws: IntentFailure.self) { try await controller.results(of: [folder.file("Long.mov")], preset: Preset.builtIn("every-frame"), in: out) }
        guard case .file("Long.mov", let reason) = failure else { Issue.record("\(String(describing: failure))"); return }
        #expect(reason.filter(\.isNumber).contains("5100") && queue.jobs.isEmpty)
        #expect(try names(in: out) == ["A", "B"])
    }

    @Test func shortcutsMakesOneFilmOfManyPictures() async throws {
        let harbour = try await pictures(8), files = (1...8).map { harbour.appendingPathComponent(String(format: "%03d.jpg", $0)) }
        var settings = SequenceSettings()
        settings.speed = .secondsPerPicture(0.25)
        let film = try await controller.film(from: [harbour], preset: Preset.builtIn("gif"), settings: settings, in: folder.url)
        #expect(film.path == folder.file("Harbour.gif").path && queue.jobs.isEmpty)
        // A film can't be made of one picture, or with a preset that leaves films as they are.
        let sizes: [([URL], String)] = [([files[0]], "plays-everywhere"), (files, "container-only"), ([], "plays-everywhere")]
        for (some, id) in sizes { await #expect(throws: IntentFailure.self) { try await controller.film(from: some, preset: Preset.builtIn(id), settings: settings, in: folder.url) } }
        #expect(queue.jobs.isEmpty)
        // Taken off the list while it is still being looked at: Shortcuts is told, and doesn't wait for ever.
        let waiting = Task { try await controller.film(from: files, preset: nil, settings: settings, in: folder.url) }
        while queue.jobs.isEmpty { await Task.yield() }
        #expect(queue.jobs[0].state == .reading)
        controller.remove(Set(queue.jobs.map(\.id)))
        await #expect(throws: IntentFailure.self) { try await waiting.value }
    }

    /// What Shortcuts itself calls, with files, with pictures that have none, and in each order.
    @Test func theShortcutsActionTakesPicturesInAnyOrder() async throws {
        let harbour = try await pictures(3), data = try (1...3).map { try Data(contentsOf: harbour.appendingPathComponent("00\($0).jpg")) }
        let action = MakeVideoIntent()
        // Two of the same name, and one whose name doesn't say what it is.
        action.pictures = [IntentFile(data: data[0], filename: "Beach 10.jpg"), IntentFile(data: data[1], filename: "Beach 2.jpg"), IntentFile(data: data[2], filename: "Beach 2.jpg"), IntentFile(data: data[0], filename: "Beach 1", type: .jpeg)]
        action.preset = PresetEntity(Preset.builtIn("apng")!)
        action.picturesPerSecond = 4
        for order in [PictureOrder.name, .dateTaken, .given] {
            action.order = order
            let film = try #require(try await action.perform().value), file = try #require(film.fileURL)
            #expect(film.filename == "Beach.png" && NSImage(contentsOf: file) != nil)
            #expect(CGImageSourceCreateWithURL(file as CFURL, nil).map(CGImageSourceGetCount) == 4)
            #expect(try names(in: file.deletingLastPathComponent().appendingPathComponent("Video")) == ["Beach 1.jpeg", "Beach 10.jpg", "Beach 2 2.jpg", "Beach 2.jpg"])
        }
        for (keepsOrder, names) in [(false, ["Beach 1.jpeg", "Beach 2 2.jpg", "Beach 2.jpg", "Beach 10.jpg"]), (true, ["Beach 10.jpg", "Beach 2.jpg", "Beach 2 2.jpg", "Beach 1.jpeg"])] {
            #expect(try MakeVideoIntent.files(of: action.pictures, in: folder.file("Loose"), keepsOrder: keepsOrder).map(\.lastPathComponent) == names)
        }
        #expect(try data == (1...3).map { try Data(contentsOf: harbour.appendingPathComponent("00\($0).jpg")) })
        action.preset = PresetEntity(Preset.builtIn("under-10-mb")!)
        await #expect(throws: IntentFailure.self) { try await action.perform() }
        let offered = try await FilmPresetOptions().results().map(\.id)
        #expect(offered.contains("transparent") && offered.contains("gif") && !offered.contains("container-only") && !offered.contains("every-frame") && !offered.contains("mp3"))
    }

    @Test func aWatchedFolderTakesPicturesOutOfEachNewFilm() async throws {
        let inbox = folder.file("In")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let store = WatchedFolders(file: folder.file("folders.json"), controller: controller, presets: PresetStore(file: folder.file("presets.json")), pause: .milliseconds(150))
        store.start()
        try store.add(inbox)
        store.setPreset("every-frame", of: store.folders[0].id)
        let out = URL(fileURLWithPath: store.folders[0].output)
        try await draw("Short.mov", "testsrc2=s=320x240:r=30:d=1 -c:v hevc_videotoolbox -allow_sw 1 -tag:v hvc1")
        try await long("Long.mov")
        for name in ["Short.mov", "Long.mov"] { try FileManager.default.moveItem(at: folder.file(name), to: inbox.appendingPathComponent(name)) }
        try await until { queue.jobs.count == 2 && queue.jobs.allSatisfy(\.hasEnded) }
        // The short one is done; the other waits for somebody, without a window that asks.
        let long = try #require(queue.jobs.first { $0.name == "Long.mov" })
        #expect(long.state == .ready && long.needsConfirmation && long.frames?.files == 5100 && controller.confirming == nil)
        #expect(try names(in: out) == ["Short"] && names(in: out.appendingPathComponent("Short")).count == 30)
        // Not even together with everything else that is ready.
        controller.start()
        #expect(!queue.isWorking && controller.confirming === long)
        store.remove(store.folders[0].id)
    }

    @Test func aQuickActionWaitsToo() async throws {
        try await long("Long.mov")
        controller.setPreset(Preset.builtIn("every-frame")!, for: .video)
        controller.addFromQuickAction([folder.file("Long.mov")])
        try await until { queue.jobs.first?.needsConfirmation == true && queue.jobs[0].state == .ready }
        #expect(controller.confirming == nil && !FileManager.default.fileExists(atPath: folder.file("Long").path))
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
        try await draw("One.mov", "testsrc2=s=320x240:r=30:d=1 -c:v hevc_videotoolbox -allow_sw 1 -tag:v hvc1")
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
