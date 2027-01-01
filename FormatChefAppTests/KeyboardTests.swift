import AppKit
import FormatChefCore
import SwiftUI
import Testing
@testable import FormatChef

/// The keys in the list, sent to a window that is never brought to the front.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "clicks don't arrive in a window on the Macs of CI"))
struct KeyboardTests {
    private func press(_ window: NSWindow, _ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        try await Task.sleep(for: .milliseconds(150))
    }

    private func click(_ window: NSWindow, _ place: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            try await Task.sleep(for: .milliseconds(80))
        }
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func arrowsAndSelectAllWorkAfterAClickOnAFile() async throws {
        let folder = try Folder(), controller = QueueController.shared
        for name in ["1.txt", "2.txt", "3.txt"] { try folder.write(name, "not a film") }
        controller.remove(Set(controller.queue.jobs.map(\.id)))
        let ids = controller.queue.add(["1.txt", "2.txt", "3.txt"].map { folder.file($0) }).map(\.id)
        defer { controller.remove(Set(ids)) }
        AppNavigationState.shared.sidebarSelection = .all
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 920, height: 612), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView())
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        // From the bottom of the window up, until a click lands on a file.
        controller.selection = []
        for y in stride(from: 40.0, to: 560, by: 30) where controller.selection.isEmpty { try await click(window, NSPoint(x: 400, y: y)) }
        let clicked = try #require(controller.selection.first.flatMap(ids.firstIndex(of:)), "no click landed on a file")
        #expect(clicked == 2)

        try await press(window, "\u{F700}", 126, [.numericPad, .function])
        #expect(controller.selection == [ids[1]], "after the up arrow, focus on \(String(describing: window.firstResponder))")
        // What the Edit menu does: the first one from the focus up that knows the command gets it.
        let selectAll = #selector(NSResponder.selectAll(_:))
        var responder = window.firstResponder
        while let next = responder, !next.responds(to: selectAll) { responder = next.nextResponder }
        #expect(NSApp.sendAction(selectAll, to: try #require(responder, "Select All is off"), from: nil))
        try await Task.sleep(for: .milliseconds(150))
        #expect(controller.selection == Set(ids))
        try await press(window, "\u{7F}", 51)
        #expect(controller.queue.jobs.isEmpty)
    }
}
