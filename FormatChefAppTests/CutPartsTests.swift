import AppKit
import FormatChefCore
import SwiftUI
import Testing
@testable import FormatChef

struct CutPartsTests {
    /// Start and end of each part, in whole seconds.
    private func times(_ cut: CutParts) -> [[Int]] { cut.parts.map { [Int($0.start.rounded()), Int($0.end.rounded())] } }

    @Test func aPartStaysBetweenItsNeighbours() {
        var cut = CutParts(duration: 100, frame: 0.04, cuts: [TimeRangeCut(start: 10, end: 20), TimeRangeCut(start: 30, end: 40), TimeRangeCut(start: 50, end: 60)])
        cut.choose(1)
        cut.set(start: 5)
        cut.set(end: 90)
        #expect(times(cut) == [[10, 20], [20, 50], [50, 60]] && cut.shown == 50)
        cut.set(start: 80)
        #expect(abs(cut.part.duration - 0.04) < 0.0001 && cut.part.end == 50)
        // Between two neighbours that leave no more room than a picture, nothing turns around.
        cut.set(end: 0)
        #expect(cut.part.end > cut.part.start && cut.part.end <= 50)
        cut.choose(9)
        cut.set(end: 1000)
        #expect(cut.chosen == 2 && cut.part.end == 100)
    }

    @Test func splittingAddingAndLeavingOut() {
        var cut = CutParts(duration: 100, frame: 0.04)
        #expect(!cut.canSplit && !cut.canAdd && cut.isWhole(cut.part))
        cut.show(40)
        #expect(cut.canSplit)
        cut.splitHere()
        #expect(times(cut) == [[0, 40], [40, 100]] && cut.chosen == 1 && !cut.canSplit)
        // Two that touch are the whole file again.
        #expect(cut.joined.count == 1 && cut.isWhole(cut.joined[0]))
        cut.show(60)
        cut.splitHere()
        cut.show(50)
        cut.removePart()
        #expect(times(cut) == [[0, 40], [60, 100]] && cut.chosen == 0 && cut.joined.count == 2)
        #expect(cut.canAdd)
        cut.addPart()
        #expect(times(cut) == [[0, 40], [45, 55], [60, 100]] && cut.chosen == 1 && cut.shown == 45)
        cut.removePart()
        cut.removePart()
        cut.removePart()
        #expect(times(cut) == [[60, 100]])
        // Where the film is shown comes before the largest gap.
        cut = CutParts(duration: 100, frame: 0.04, cuts: [TimeRangeCut(start: 80, end: 90)])
        cut.show(95)
        cut.addPart()
        #expect(times(cut) == [[80, 90], [93, 98]] && cut.chosen == 1)
    }

    @Test func dividingTakesAllOfIt() {
        var cut = CutParts(duration: 100, frame: 0.04)
        cut.divide(every: 30)
        #expect(times(cut) == [[0, 30], [30, 60], [60, 90], [90, 100]])
        cut.divide(every: 100.0 / 3)
        #expect(cut.parts.count == 3 && cut.parts[2].end == 100)
        // Not one more for the last hundredth of a second.
        cut = CutParts(duration: 60.01, frame: 0.04)
        cut.divide(every: 30)
        #expect(cut.parts.count == 2 && cut.parts[1].end == 60.01)
        #expect(!cut.canDivide(every: 60.01) && !cut.canDivide(every: 0.1) && cut.canDivide(every: 0.5))
    }
}

/// The window itself, off the screen, with real clicks.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "clicks don't arrive in a window on the Macs of CI"))
struct CutSheetTests {
    private func click(_ window: NSWindow, _ place: NSPoint) async throws {
        // Both at once: some controls wait for the button to come up and hold everything else until then.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)), atStart: false)
        }
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func aSoundIsSplitAtAClickAndPutInTheListAsTwoFiles() async throws {
        let folder = try Folder(), controller = QueueController.shared, queue = controller.queue
        let file = folder.file("Talk.wav")
        let exit = try await ToolProcess(AppPaths.tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=440:d=100:r=8000", file.path]).run()
        try #require(exit.succeeded)
        controller.remove(Set(queue.jobs.map(\.id)))
        let job = queue.add([file])[0]
        let end = Date().addingTimeInterval(20)
        while job.state != .ready, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        defer { controller.remove(Set(queue.jobs.map(\.id))) }

        let size = NSSize(width: 760, height: 436)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: 0), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CutSheet(job: job, info: try #require(job.info)).themed().environment(\.locale, Locale(identifier: "en")).ignoresSafeArea())
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let top = window.contentView!.bounds.height
        // The middle of the strip, then Split here, then "A file for each", then the button at the bottom.
        try await click(window, NSPoint(x: 380, y: top - 280))
        try await click(window, NSPoint(x: 70, y: top - 350))
        try await click(window, NSPoint(x: 690, y: top - 350))
        try await click(window, NSPoint(x: 690, y: top - 408))
        #expect(queue.jobs.map(\.options.partNumber) == [1, 2])
        #expect(queue.jobs.compactMap(\.options.cut).map { Int($0.duration.rounded()) } == [50, 50])
        #expect(controller.selection == Set(queue.jobs.map(\.id)))
    }
}
