import AppKit
@testable import FormatChefCore
import SwiftUI
import Testing
@testable import FormatChef

/// How long the window ever stands still with ten thousand pictures in it. Runs only when `PERFORMANCE` names a folder for the figures.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERFORMANCE"] != nil))
struct MainThreadTests {
    /// Ticks every 16 ms on the main thread and keeps the longest wait between two of them.
    @MainActor
    private final class Clock {
        private var timer: Timer?
        private var last = ProcessInfo.processInfo.systemUptime
        private var longest = 0.0

        init() {
            let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func tick() {
            let now = ProcessInfo.processInfo.systemUptime
            longest = max(longest, now - last)
            last = now
        }

        /// Since it was last asked, in milliseconds.
        func lap() -> Int {
            tick()
            defer { longest = 0 }
            return Int(longest * 1000)
        }

        func stop() { timer?.invalidate() }
    }

    private let controller = QueueController.shared
    private var queue: ConversionQueue { controller.queue }

    private func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(120)
        while !condition() {
            try #require(Date() < end, "waited too long")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func note(_ line: String) throws {
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PERFORMANCE"]!).appendingPathComponent("main-thread.txt")
        try Data((((try? String(contentsOf: file, encoding: .utf8)) ?? "") + line + "\n").utf8).write(to: file)
    }

    private func window() -> NSWindow {
        AppNavigationState.shared.sidebarSelection = .all
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 1200, height: 760), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView())
        window.orderBack(nil)
        return window
    }

    /// Pictures of 12 megapixels, a few of them under many names.
    private func pictures(_ count: Int, _ size: String, in folder: Folder) async throws -> URL {
        let drawn = folder.file("Drawn"), all = folder.file("Film")
        for folder in [drawn, all] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let exit = try await ToolProcess(AppPaths.tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "gradients=s=1000x750:r=30:d=1:speed=0.02,noise=alls=20:allf=t,scale=\(size):flags=bicubic,format=yuvj420p", "-frames:v", "20", "-q:v", "4", drawn.path + "/%d.jpg"]).run()
        try #require(exit.succeeded)
        try await Task.detached {
            for number in 0..<count { try FileManager.default.linkItem(at: drawn.appendingPathComponent("\(number % 20 + 1).jpg"), to: all.appendingPathComponent("IMG_\(number).jpg")) }
        }.value
        return all
    }

    @Test func tenThousandPicturesAsOneFilmNeverStopTheWindow() async throws {
        let folder = try Folder(), film = try await pictures(10_000, "4000x3000", in: folder), window = window()
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let clock = Clock()
        defer { clock.stop() }
        // What any first file costs a new window, for comparison.
        let few = (1...3).map { folder.file("Drawn/\($0).jpg") }
        controller.makeFilm(from: few)
        try await until { queue.jobs.first?.state == .ready }
        try await Task.sleep(for: .seconds(1))
        let first = clock.lap()
        controller.remove(Set(queue.jobs.map(\.id)))
        try await Task.sleep(for: .seconds(1))
        let emptied = clock.lap()
        controller.makeFilm(from: [film])
        try await until { queue.jobs.first?.state == .ready }
        try await Task.sleep(for: .seconds(1))
        let added = clock.lap()
        queue.apply(Preset.builtIn("smaller")!, to: Set(queue.jobs.map(\.id)))
        controller.start()
        try await Task.sleep(for: .seconds(12))
        let running = clock.lap(), pictures = queue.jobs[0].progress.fraction * 10_000
        controller.cancel(Set(queue.jobs.map(\.id)))
        try await Task.sleep(for: .seconds(2))
        let cancelled = clock.lap()
        controller.remove(Set(queue.jobs.map(\.id)))
        try await Task.sleep(for: .seconds(1))
        let removed = clock.lap()
        try note("three pictures: added \(first), removed \(emptied); one film: added \(added), running \(running) (\(Int(pictures / 12)) pictures a second), cancelled \(cancelled), removed \(removed) ms")
        #expect(max(added, running, cancelled) <= 100)
        // The empty page is drawn anew, however few files there were.
        #expect(max(first, emptied, removed) <= 250)
    }

    @Test func tenThousandRowsNeverStopTheWindow() async throws {
        let folder = try Folder(), all = try await pictures(10_000, "64x48", in: folder), window = window()
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let clock = Clock()
        defer { clock.stop() }
        controller.add([all])
        try await until { queue.jobs.count == 10_000 && !queue.jobs.contains { $0.state == .reading } }
        try await Task.sleep(for: .seconds(1))
        let added = clock.lap()
        controller.selection = Set(queue.jobs.map(\.id))
        try await Task.sleep(for: .seconds(1))
        let selected = clock.lap()
        controller.makeFilm(of: controller.selection)
        try await until { queue.jobs.count == 1 && queue.jobs[0].state == .ready }
        try await Task.sleep(for: .seconds(1))
        let joined = clock.lap()
        controller.separatePictures(queue.jobs[0].id)
        try await until { queue.jobs.count == 10_000 && !queue.jobs.contains { $0.state == .reading } }
        let apart = clock.lap()
        controller.start()
        try await Task.sleep(for: .seconds(5))
        let running = clock.lap()
        controller.cancel(Set(queue.jobs.map(\.id)))
        try await Task.sleep(for: .seconds(1))
        let cancelled = clock.lap()
        controller.remove(Set(queue.jobs.map(\.id)))
        try await Task.sleep(for: .seconds(1))
        let removed = clock.lap()
        try note("10,000 rows: added \(added), all chosen \(selected), made one \(joined), taken apart \(apart), running \(running), cancelled \(cancelled), removed \(removed) ms")
        #expect(max(added, selected, joined, apart, running, cancelled, removed) <= 250)
    }
}
