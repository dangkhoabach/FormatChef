import AppKit
@testable import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

/// The panel that asks what files from Finder should become.
@MainActor
@Suite(.serialized)
struct QuickPickerTests {
    let folder: Folder
    let settings: SettingsStore
    let presets: PresetStore
    let controller: QueueController
    let picker: QuickPicker

    init() throws {
        folder = try Folder()
        settings = SettingsStore(file: folder.file("settings.json"))
        presets = PresetStore(file: folder.file("presets.json"))
        controller = QueueController(settings: settings, presets: presets, temporaryFiles: folder.file("temporary.json"), saved: folder.file("queue.json"), sequences: folder.file("Sequences"))
        picker = QuickPicker(controller: controller, presets: presets)
    }

    func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < end, "waited too long: \(picker.phase) \(controller.queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func make(_ name: String, _ arguments: String) async throws -> URL {
        let file = folder.file(name)
        let exit = try await ToolProcess(AppPaths.tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y"] + arguments.split(separator: " ").map(String.init) + [file.path]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
        return file
    }

    func song(_ name: String) async throws -> URL { try await make(name, "-f lavfi -i sine=440:d=2 -ac 2") }
    func image(_ name: String) async throws -> URL { try await make(name, "-f lavfi -i testsrc2=s=640x480 -frames:v 1") }

    func offer(_ infos: [MediaInfo], own: [Preset] = []) -> QuickOffer {
        QuickOffer(infos.map { (URL(fileURLWithPath: "/a"), $0) }, usual: { .initial(for: $0) }, own: own)
    }

    // MARK: - What is offered

    @Test func onlyWhatEveryFileCanBecomeIsOffered() {
        let film = MediaInfo(kind: .video, video: VideoStream(codec: "h264", size: PixelSize(1920, 1080)), audio: [AudioStream(codec: "aac")])
        let silent = MediaInfo(kind: .video, video: VideoStream(codec: "h264", size: PixelSize(1920, 1080)))
        let sound = MediaInfo(kind: .audio, audio: [AudioStream(codec: "mp3")]), picture = MediaInfo(kind: .image, imageSize: PixelSize(100, 100))
        #expect(offer([film]).rows.map(\.kind) == [.video, .underASize, .audio, .animation, .frames])
        #expect(offer([silent]).rows.map(\.kind) == [.video, .underASize, .animation, .frames])
        #expect(offer([film, sound]).rows.map(\.kind) == [.audio] && offer([film, sound]).usual.count == 2)
        #expect(offer([picture]).rows.map(\.kind) == [.underASize, .image] && offer([picture]).together == nil)
        #expect(offer([film, picture]).rows.isEmpty)
        #expect(offer([]).usual.isEmpty)
        #expect(offer([picture, picture]).together == .film)
        #expect(offer([sound, picture, sound]).together == .still(picture: URL(fileURLWithPath: "/a"), size: PixelSize(100, 100), sounds: Array(repeating: URL(fileURLWithPath: "/a"), count: 2)))
        // The usual one is the large button, and nothing is there twice or missing.
        let all = offer([film]).rows.flatMap { $0.presets + $0.more }.map(\.id)
        #expect(!all.contains("plays-everywhere") && Set(all).count == all.count)
        #expect(Set(all + ["plays-everywhere"]) == Set(Preset.builtIn.filter { $0.settings.accepts(film) }.map(\.id)))
        let own = [Preset(name: "Mine", settings: Preset.builtIn("mp3")!.settings), Preset(name: "Photos", settings: Preset.builtIn("jpeg")!.settings)]
        #expect(offer([sound], own: own).rows.last?.presets.map(\.name) == ["Mine"])
    }

    @Test func thePanelStaysOnTheScreen() {
        let visible = NSRect(x: 0, y: 50, width: 1440, height: 800), width = QuickPickerView.width
        #expect(QuickPicker.frame(height: 300, corner: NSPoint(x: 500, y: 700), visible: visible) == NSRect(x: 500, y: 400, width: width, height: 300))
        for corner in [NSPoint(x: -50, y: 20), NSPoint(x: 1439, y: 60), NSPoint(x: 1439, y: 900), NSPoint(x: 0, y: 900)] {
            #expect(visible.contains(QuickPicker.frame(height: 400, corner: corner, visible: visible)))
        }
    }

    // MARK: - One click

    @Test func oneClickConverts() async throws {
        let files = [try await song("a.wav"), try await song("b.wav")]
        picker.read(files)
        try await until { if case .choosing = picker.phase { true } else { false } }
        // Nothing is in the list before somebody has chosen.
        #expect(controller.queue.jobs.isEmpty)
        picker.choose(Preset.builtIn("flac"))
        #expect(picker.phase == .converting && controller.queue.jobs.count == 2)
        try await until { picker.hasEnded }
        #expect(picker.results.map(\.file.lastPathComponent) == ["a.flac", "b.flac"] && picker.failures.isEmpty && picker.fraction == 1)
    }

    @Test func returnGivesEachTheUsual() async throws {
        settings.settings.presetIDs["audio"] = "wav"
        picker.read([try await song("a.mp3"), try await image("b.png"), folder.file("gone.mp4")])
        try await until { if case .choosing = picker.phase { true } else { false } }
        #expect(picker.infos.count == 2)
        picker.choose(nil)
        try await until { picker.hasEnded }
        #expect(picker.results.map(\.file.lastPathComponent) == ["a.wav", "b.jpg"] && picker.failures == [.sourceMissing])
    }

    @Test func aPictureAndASongBecomeAFilm() async throws {
        picker.read([try await image("cover.png"), try await song("song.mp3")])
        try await until { if case .choosing = picker.phase { true } else { false } }
        guard case .choosing(let offer) = picker.phase, let together = offer.together else { Issue.record("nothing together"); return }
        picker.choose(together)
        try await until { picker.hasEnded }
        #expect(picker.results.map(\.file.lastPathComponent) == ["song.mp4"] && picker.results[0].size == PixelSize(640, 480))
    }

    @Test func picturesBecomeOneFilm() async throws {
        picker.read([try await image("1.png"), try await image("2.png"), try await image("3.png")])
        try await until { if case .choosing = picker.phase { true } else { false } }
        picker.choose(.film)
        try await until { picker.hasEnded }
        #expect(picker.results.count == 1 && picker.results.first?.file.pathExtension == "mp4")
    }

    @Test func whatCantBeReadSaysSo() async throws {
        try folder.write("notes.docx", "not a film")
        picker.read([folder.file("notes.docx")])
        try await until { picker.phase == .useless(.unreadable) }
    }

    /// The panel takes the keyboard without bringing the app forward, and goes like a menu.
    @Test func thePanelOpensAndCloses() async throws {
        let file = try await image("a.png")
        picker.ask([file])
        #expect(picker.isOpen)
        try await until { if case .choosing = picker.phase { true } else { false } }
        picker.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(!picker.isOpen && picker.files.isEmpty && controller.queue.jobs.isEmpty)
    }

    @Test func askingCanBeTurnedOff() throws {
        #expect(AppSettings().asksFirst && !AppSettings().keepsDates)
        // Settings of an older version don't know it yet.
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"version":1,"notifies":true}"#.utf8))
        #expect(old.asksFirst && old.notifies && !old.keepsDates)
    }

    // MARK: - Let go on the icon in the menu bar

    @Test func filesCanBeLetGoOnTheIcon() throws {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        var taken: [URL] = []
        let drop = StatusDrop(button: item.button) { taken += $0 }
        #expect(item.button?.window?.delegate === drop)
        let board = NSPasteboard(name: NSPasteboard.Name("FormatChefTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        let sender = Dragged(board)
        #expect(drop.draggingEntered(sender) == [] && !drop.performDragOperation(sender))
        board.writeObjects([URL(fileURLWithPath: "/tmp/a.mov") as NSURL, URL(fileURLWithPath: "/tmp/b.png") as NSURL])
        #expect(drop.draggingEntered(sender) == .copy && drop.performDragOperation(sender))
        #expect(taken.map(\.lastPathComponent) == ["a.mov", "b.png"])
    }
}

/// What AppKit says about something being dragged.
@MainActor
private final class Dragged: NSObject, @MainActor NSDraggingInfo {
    private let board: NSPasteboard
    var draggingPasteboard: NSPasteboard { board }

    init(_ board: NSPasteboard) {
        self.board = board
        super.init()
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
