import Foundation
import Testing
@testable import FormatChefCore

@MainActor
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct QueueTests {
    let folder: Folder
    let queue: ConversionQueue

    init() throws {
        folder = try Folder()
        queue = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lightLimit: 3)
    }

    func until(_ seconds: Double = 60, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < end, "waited too long: \(queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func add(_ names: [String], size: String = "640x360", seconds: Double = 2) async throws -> [ConversionJob] {
        for name in names {
            if name.hasSuffix("wav") { try await makeTone(folder.file(name), seconds: seconds) } else { try await makeClip(folder.file(name), size: size, seconds: seconds) }
        }
        let jobs = queue.add(names.map(folder.file))
        try await until { jobs.allSatisfy { $0.state != .reading } }
        return jobs
    }

    func isDone(_ job: ConversionJob) -> Bool { if case .done = job.state { true } else { false } }

    @Test func filesGetThePresetOfTheirKindAndAreNotAddedTwice() async throws {
        queue.presets[.audio] = Preset.builtIn("flac")
        let jobs = try await add(["a.mp4", "b.wav"])
        #expect(jobs.map(\.presetID) == ["plays-everywhere", "flac"] && jobs.allSatisfy(\.canStart))
        #expect(queue.add([folder.file("a.mp4")]).isEmpty && queue.jobs.count == 2)
        try Data("no".utf8).write(to: folder.file("c.mp4"))
        let bad = queue.add([folder.file("c.mp4")])
        try await until { bad[0].state != .reading }
        #expect(bad[0].state == .unusable(.unreadable) && !bad[0].canStart)
    }

    @Test func oneVideoAtATimeWithSoundBesideIt() async throws {
        let jobs = try await add(["a.mp4", "b.mp4", "c.mp4"], size: "1280x720", seconds: 4) + add(["d.wav", "e.wav"], seconds: 30)
        queue.apply(Preset.builtIn("smaller")!, to: Set(jobs.prefix(3).map(\.id)))
        var finished = 0
        queue.onFinished = { finished += 1 }
        queue.start()
        #expect(jobs.map(\.state) == [.running, .waiting, .waiting, .running, .running])
        while queue.isWorking {
            #expect(jobs.prefix(3).count(where: \.isActive) <= 1)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(jobs.allSatisfy(isDone) && finished == 1)
        #expect(queue.overall.fraction == 1)
    }

    /// A small film after a large one is not taken to need as long for each of its seconds.
    @Test func theTimeLeftCountsTheSizeOfThePicture() async throws {
        let jobs = try await add(["large.mp4"], size: "3840x2160", seconds: 4) + add(["small.mp4"], size: "1280x720", seconds: 4)
        queue.apply(Preset.builtIn("smaller")!, to: Set(jobs.map(\.id)))
        #expect(abs(jobs[0].work / jobs[1].work - 9) < 0.1)
        jobs[0].state = .running
        jobs[0].progress = ConversionProgress(fraction: 0.5, speed: 1, secondsLeft: 9)
        jobs[1].state = .waiting
        let left = try #require(queue.overall.secondsLeft)
        #expect(abs(left - 11) < 0.1)
        jobs[0].state = .ready
        jobs[1].state = .ready
    }

    @Test func cancellingWhatWaitsAndWhatRuns() async throws {
        let jobs = try await add(["a.mp4", "b.mp4", "c.mp4"], size: "1920x1080", seconds: 10)
        queue.apply(Preset.builtIn("smallest")!, to: Set(jobs.map(\.id)))
        queue.start()
        queue.cancel([jobs[1].id])
        #expect(jobs[1].state == .ready)
        queue.cancel([jobs[0].id])
        #expect(jobs[0].state == .cancelled)
        // The next one starts on its own.
        #expect(jobs[2].state == .running)
        await queue.shutDown()
        #expect(jobs[2].state == .cancelled && folder.names == ["a.mp4", "b.mp4", "c.mp4"])
        // And again.
        queue.apply(Preset.builtIn("mp3")!, to: [jobs[0].id])
        queue.retry([jobs[0].id])
        try await until { !queue.isWorking }
        #expect(isDone(jobs[0]) && folder.names.contains("a.mp3"))
    }

    @Test func pausingStopsEverythingAndResumingGoesOn() async throws {
        let jobs = try await add(["a.mp4", "b.mp4"], size: "1280x720", seconds: 6)
        queue.apply(Preset.builtIn("smaller")!, to: Set(jobs.map(\.id)))
        queue.start()
        queue.pause()
        #expect(jobs.map(\.state) == [.paused, .waiting] && queue.isPaused)
        try await Task.sleep(for: .milliseconds(300))
        #expect(jobs.map(\.state) == [.paused, .waiting])
        queue.resume()
        try await until { !queue.isWorking }
        #expect(jobs.allSatisfy(isDone))
    }

    @Test func changingADoneFileMakesItReadyAgain() async throws {
        let job = try await add(["a.wav"])[0]
        queue.start()
        // Not while it runs.
        queue.change([job.id]) { $0.setFormat(.wav) }
        #expect(job.settings.format == .mp3 && job.presetID == "mp3")
        try await until { isDone(job) }
        queue.change([job.id]) { $0.audio.bitRate = 320 }
        #expect(job.state == .ready && job.presetID == nil)
        // A preset for moving pictures does not fit a sound.
        queue.apply(Preset.builtIn("gif")!, to: [job.id])
        #expect(job.settings.format == .mp3)
        // A setting that asks for what the file doesn't have can't be started.
        queue.change([job.id]) { $0.setFormat(.mp4) }
        #expect(!job.canStart && queue.startable.isEmpty)
    }

    @Test func theOrderIsTheUsers() async throws {
        let jobs = try await add(["a.wav", "b.wav", "c.wav", "d.wav"])
        queue.move([jobs[3].id], before: jobs[1].id)
        #expect(queue.jobs.map(\.source.lastPathComponent) == ["a.wav", "d.wav", "b.wav", "c.wav"])
        queue.move([jobs[0].id, jobs[1].id], before: nil)
        #expect(queue.jobs.map(\.source.lastPathComponent) == ["d.wav", "c.wav", "a.wav", "b.wav"])
        queue.remove([jobs[2].id])
        #expect(queue.jobs.count == 3)
    }

    @Test func theSizeIsToldBeforeAndAgainAfterAChange() async throws {
        let jobs = try await add(["a.mp4", "b.wav"])
        try await until { jobs.allSatisfy { $0.estimate != nil } }
        #expect(jobs[1].estimate == 48_000)
        #expect(queue.totals.count == 2 && queue.totals.after == jobs[0].estimate! + 48_000)
        queue.change([jobs[1].id]) { $0.audio.bitRate = 320 }
        #expect(jobs[1].estimate == nil)
        try await until { jobs[1].estimate == 80_000 }
        queue.start()
        try await until { !queue.isWorking }
        #expect(isDone(jobs[1]) && abs(Double(jobs[1].expectedBytes!) - 80_000) < 8_000)
    }
}
