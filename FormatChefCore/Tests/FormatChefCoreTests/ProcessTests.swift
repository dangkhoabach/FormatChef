import Foundation
import Testing
@testable import FormatChefCore

@Suite(.serialized)
struct ToolProcessTests {
    let shell = URL(fileURLWithPath: "/bin/sh")

    static var openFiles: Int { (0..<Int32(getdtablesize())).count { fcntl($0, F_GETFD) != -1 } }

    @Test func manyInARowLeaveNoFilesOpen() async throws {
        _ = try await ToolProcess(shell, arguments: ["-c", "true"]).run()
        let before = Self.openFiles
        for _ in 0..<200 { _ = try await ToolProcess(shell, arguments: ["-c", "echo a; echo b >&2"]).run() }
        // Other tests open files of their own meanwhile.
        #expect(Self.openFiles - before < 40)
    }

    @Test func noLineIsLostNotEvenTheLast() async throws {
        for _ in 0..<20 {
            let lines = Lines()
            let exit = try await ToolProcess(shell, arguments: ["-c", "i=0; while [ $i -lt 3000 ]; do echo $i; i=$((i+1)); done; printf end; echo bad >&2; exit 3"]) { lines.append($0) }.run()
            #expect(lines.all.count == 3001 && lines.all.last == "end")
            #expect(exit.status == 3 && !exit.succeeded && exit.errorLines == ["bad"])
        }
    }

    @Test func onlyTheEndOfALongLogIsKept() async throws {
        let exit = try await ToolProcess(shell, arguments: ["-c", "i=0; while [ $i -lt 1000 ]; do echo $i >&2; i=$((i+1)); done"]).run()
        #expect(exit.errorLines.count == ToolProcess.keptLines && exit.errorLines.last == "999")
    }

    @Test func aMissingToolIsAnErrorNotAHang() async {
        await #expect(throws: (any Error).self) { try await ToolProcess(URL(fileURLWithPath: "/nowhere/ffmpeg"), arguments: []).run() }
    }

    @Test func oneThatDoesNotListenIsEndedAnyway() async throws {
        let process = ToolProcess(shell, arguments: ["-c", "trap '' TERM; exec sleep 30"]), started = Date()
        let task = Task { try await process.run() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        #expect(try await task.value.succeeded == false && Date().timeIntervalSince(started) < 5)
    }

    @Test func whatIsWrittenToThePipeArrives() async throws {
        let pipe = Pipe(), lines = Lines(), text = Data((0..<20_000).map { "\($0)\n" }.joined().utf8)
        let process = ToolProcess(URL(fileURLWithPath: "/bin/cat"), arguments: [], input: pipe.fileHandleForReading) { lines.append($0) }
        Thread.detachNewThread {
            try? pipe.fileHandleForWriting.write(contentsOf: text)
            try? pipe.fileHandleForWriting.close()
        }
        #expect(try await process.run().succeeded && lines.all.count == 20_000 && lines.all.last == "19999")
    }

    @Test func cancellingWakesAndEndsAPausedProcess() async throws {
        let process = ToolProcess(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        process.pause()
        let started = Date()
        let task = Task { try await process.run() }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(try await task.value.status != 0)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func aPausedProcessMovesALittleNowAndThen() async throws {
        let lines = Lines()
        let process = ToolProcess(shell, arguments: ["-c", "while true; do echo x; done"], breathInterval: 1) { lines.append($0) }
        let task = Task { try await process.run() }
        while lines.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        process.pause()
        // What it wrote before is still on its way, for longer on a Mac that is busy; after that nothing moves.
        var paused = -1
        for _ in 0..<8 where paused != lines.all.count {
            paused = lines.all.count
            try await Task.sleep(for: .milliseconds(80))
        }
        #expect(lines.all.count == paused)
        try await Task.sleep(for: .seconds(2.5))
        let breathed = lines.all.count
        #expect(breathed > paused)
        // Ended while paused, it isn't stopped again on its way out.
        task.cancel()
        #expect(try await task.value.status != 0)
    }

    @Test func anFFmpegWhoseAppIsGoneIsEnded() async throws {
        let folder = try Folder()
        // Started from a shell that ends at once, so that it is nobody's child; the other one is ours and stays.
        let input = "-nostdin -v error -re -f lavfi -i testsrc2=duration=60 -f null -"
        let shell = try await ToolProcess(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "'\(tools.ffmpeg.path)' \(input) >/dev/null 2>&1 & echo $! > '\(folder.file("pid").path)'"]).run()
        try #require(shell.succeeded)
        let orphan = try #require(pid_t(String(contentsOf: folder.file("pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let own = Process()
        own.executableURL = tools.ffmpeg
        own.arguments = input.split(separator: " ").map(String.init)
        try own.run()
        defer { own.terminate() }
        try await Task.sleep(for: .milliseconds(500))
        #expect(kill(orphan, 0) == 0)
        tools.endOrphans()
        try await Task.sleep(for: .milliseconds(300))
        #expect(kill(orphan, 0) != 0)
        #expect(own.isRunning)
    }
}
