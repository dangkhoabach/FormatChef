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
        queue = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists, lightLimit: 3)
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
        #expect(queue.sum.batch == 5 && queue.sum.batchFinished == 5)
    }

    /// A small film after a large one is not taken to need as long for each of its seconds.
    @Test func theTimeLeftCountsTheSizeOfThePicture() async throws {
        let jobs = try await add(["large.mp4"], size: "3840x2160", seconds: 4) + add(["small.mp4"], size: "1280x720", seconds: 4)
        queue.apply(Preset.builtIn("smaller")!, to: Set(jobs.map(\.id)))
        #expect(abs(jobs[0].work / jobs[1].work - 9) < 0.1)
        jobs[0].state = .running
        jobs[0].progress = ConversionProgress(fraction: 0.5, speed: 1, secondsLeft: 9)
        jobs[1].state = .waiting
        let left = try #require(queue.sum.secondsLeft)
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
        #expect(queue.sum.measured == 2 && queue.sum.after == jobs[0].estimate! + 48_000)
        queue.change([jobs[1].id]) { $0.audio.bitRate = 320 }
        #expect(jobs[1].estimate == nil)
        try await until { jobs[1].estimate == 80_000 }
        queue.start()
        try await until { !queue.isWorking }
        #expect(isDone(jobs[1]) && abs(Double(jobs[1].expectedBytes!) - 80_000) < 8_000)
    }

    @Test func filesAreJoinedInTheOrderOfTheListAndTakenApartAgain() async throws {
        let jobs = try await add(["a.mp4", "b.mp4", "c.wav", "d.mp4"])
        queue.changeOptions(jobs[1].id) { $0.cut = TimeRangeCut(start: 0.5, end: 1.5); $0.crop = CropArea(x: 0, y: 0, width: 0.5, height: 0.5) }
        #expect(!queue.canJoin([jobs[0].id]) && !queue.canJoin([jobs[0].id, jobs[2].id]))
        queue.apply(Preset.builtIn("container-only")!, to: [jobs[1].id])
        queue.move([jobs[1].id], before: jobs[0].id)
        let joined = try #require(queue.join([jobs[0].id, jobs[1].id, jobs[3].id]))
        #expect(queue.jobs.map(\.name) == ["b + 2", "c.wav"] && joined.presetID == "plays-everywhere")
        #expect(joined.info?.video?.size == PixelSize(320, 180) && abs((joined.info?.duration ?? 0) - 5) < 0.1)
        // Nothing can be copied when it comes from three files.
        queue.apply(Preset.builtIn("container-only")!, to: [joined.id])
        #expect(!joined.canStart)
        queue.apply(Preset.builtIn("plays-everywhere")!, to: [joined.id])
        // One of them by itself may be in the list as well.
        #expect(queue.add([folder.file("b.mp4")]).count == 1)
        queue.start([joined.id])
        try await until { isDone(joined) }
        #expect(folder.names.contains("b + 2.mp4"))
        queue.movePartUp(1, of: joined.id)
        #expect(joined.name == "a + 2" && joined.state == .ready && joined.info?.video?.size == PixelSize(640, 360))
        let parts = queue.separate(joined.id)
        #expect(parts.map(\.name) == ["a.mp4", "b.mp4", "d.mp4"] && queue.jobs.prefix(3).map(\.id) == parts.map(\.id))
        #expect(parts[1].options.cut == TimeRangeCut(start: 0.5, end: 1.5) && parts[1].options.crop != nil && parts.allSatisfy(\.canStart))
    }

    @Test func whatWasLeftToDoComesBackWithItsSettings() async throws {
        let jobs = try await add(["a.mp4", "b.wav", "c.wav", "d.mp4", "e.mp4"])
        queue.change([jobs[0].id]) { $0.video.maxShortSide = 240; $0.speed = 2 }
        queue.changeOptions(jobs[0].id) { $0.cut = TimeRangeCut(start: 0.5, end: 1); $0.audio = .none }
        queue.start([jobs[1].id])
        try await until { isDone(jobs[1]) }
        queue.apply(Preset.builtIn("flac")!, to: [jobs[2].id])
        let joined = try #require(queue.join([jobs[3].id, jobs[4].id]))
        try Data("no".utf8).write(to: folder.file("bad.mp4"))
        queue.add([folder.file("bad.mp4")])
        try await until { !queue.jobs.contains { $0.state == .reading } }

        // Through JSON, as it goes to the disk.
        let saved = try JSONDecoder().decode([SavedJob].self, from: JSONEncoder().encode(queue.unfinished))
        #expect(saved == queue.unfinished && saved.count == 3)
        try FileManager.default.removeItem(at: folder.file("c.wav"))
        let next = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists)
        next.restore(saved)
        while next.jobs.contains(where: { $0.state == .reading }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(next.jobs.map(\.name) == ["a.mp4", "c.wav", "d + 1"])
        #expect(next.jobs[0].settings == jobs[0].settings && next.jobs[0].options == jobs[0].options && next.jobs[0].presetID == nil && next.jobs[0].state == .ready)
        // Its disk may only be away: it is still there the time after.
        #expect(next.jobs[1].state == .unusable(.sourceMissing) && next.unfinished.count == 3 && next.unfinished[1].settings?.format == .flac)
        #expect(next.jobs[2].options == joined.options && next.jobs[2].canStart && !next.isWorking)
    }

    @Test func whatComesFromElsewhereStartsByItself() async throws {
        try await makeTone(folder.file("a.wav"))
        try await makeClip(folder.file("b.mp4"))
        let out = folder.file("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var starts = 0
        queue.onStartedByItself = { starts += 1 }
        // A preset for pictures: the film is left out without a word.
        queue.add([folder.file("b.mp4")], preset: Preset.builtIn("jpeg"), folder: out, origin: .watchedFolder)
        let song = queue.add([folder.file("a.wav")], preset: Preset.builtIn("flac"), folder: out, origin: .watchedFolder)[0]
        try await until { queue.jobs.count == 1 && isDone(song) }
        #expect(starts == 1 && FileManager.default.fileExists(atPath: out.appendingPathComponent("a.flac").path))

        // While the user has paused everything it waits too, and it does so after the next launch.
        queue.pause()
        let film = queue.add([folder.file("b.mp4")], origin: .quickAction)[0]
        try await until { film.state == .waiting }
        try await Task.sleep(for: .milliseconds(100))
        #expect(film.state == .waiting && film.presetID == "plays-everywhere" && queue.unfinished.map(\.origin) == [.quickAction])
        queue.cancel([film.id])
        #expect(queue.unfinished.map(\.origin) == [.user])
    }

    @Test func whatFinderAsksForStartsAlsoWhenItIsInTheListAlready() async throws {
        let film = try await add(["a.mp4"])[0]
        queue.apply(Preset.builtIn("mp3")!, to: [film.id])
        try await makeTone(folder.file("b.wav"))
        let song = queue.add([folder.file("b.wav")])[0]
        #expect(song.state == .reading)
        #expect(queue.add([folder.file("a.mp4"), folder.file("b.wav")], origin: .quickAction).map(\.id) == [film.id, song.id] && film.state != .ready)
        try await until { !queue.isWorking && song.hasEnded && song.state != .ready }
        // As it was set there.
        #expect(isDone(film) == false && film.state == .failed(.noAudio) || isDone(film))
        #expect(isDone(song) && queue.jobs.count == 2)
    }

    /// A long list is counted a few times a second, not after every change, and still ends with the right figures.
    @Test func aLongListIsCountedNowAndThen() async throws {
        try await makeTone(folder.file("one.wav"), seconds: 0.2)
        let names = (0..<300).map { "\($0).wav" }
        for name in names { try FileManager.default.linkItem(at: folder.file("one.wav"), to: folder.file(name)) }
        try Data("no sound".utf8).write(to: folder.file("bad.wav"))
        var times = 0
        queue.onChange = { times += 1 }
        let start = ContinuousClock.now
        let jobs = queue.add(names.map(folder.file) + [folder.file("bad.wav")])
        try await until { queue.sum.ready == 300 && !queue.sum.isReading }
        #expect(queue.sum.failed == [jobs[300].id])
        // With 301 files 7 milliseconds lie between two counts at least; a slow Mac has time for more of them.
        #expect(Double(times) <= (ContinuousClock.now - start) / .milliseconds(7) + 1)
        queue.start()
        #expect(queue.isWorking)
        try await until { queue.sum.finished.count == 300 }
        #expect(!queue.isWorking && queue.sum.allDone && queue.sum.batch == 300 && queue.sum.batchFinished == 300 && queue.sum.measured == 300)
        queue.remove(Set(jobs.map(\.id)))
        #expect(queue.sum == QueueSum())
    }
}

/// Files of sound shown with a picture, and what Finder asks for.
@MainActor
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct StillFilmQueueTests {
    let folder: Folder
    let queue: ConversionQueue

    init() throws {
        folder = try Folder()
        queue = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists)
    }

    func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < end, "waited too long: \(queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func add(_ names: [String]) async throws -> [ConversionJob] {
        for name in names {
            switch (name as NSString).pathExtension {
            case "png": try folder.write(Drawn.data(Drawn.photo(1, PixelSize(800, 600)), "public.png"), name)
            case "wav": try await makeTone(folder.file(name), seconds: 2)
            default: try await makeClip(folder.file(name), seconds: 1)
            }
        }
        let jobs = queue.add(names.map(folder.file))
        try await until { jobs.allSatisfy { $0.state != .reading } }
        return jobs
    }

    @Test func aPictureAndSongsInTheListBecomeFilms() async throws {
        let jobs = try await add(["cover.png", "a.wav", "b.wav", "film.mp4", "other.png"])
        let ids = Set(jobs.prefix(3).map(\.id))
        #expect(queue.canMakeStillFilm(of: ids))
        for not in [[jobs[0], jobs[4]], [jobs[1], jobs[2]], [jobs[0]], [jobs[0], jobs[4], jobs[1]], [jobs[0], jobs[1], jobs[3]]] { #expect(!queue.canMakeStillFilm(of: Set(not.map(\.id)))) }
        queue.presets[.video] = Preset.builtIn("container-only")
        let films = queue.makeStillFilms(of: ids)
        #expect(films.map(\.name) == ["a.wav", "b.wav"] && queue.jobs.count == 4)
        // The usual preset leaves the picture as it is, and there is none yet.
        #expect(films.allSatisfy { $0.info?.kind == .video && $0.info?.video?.size == PixelSize(800, 600) && $0.presetID == "plays-everywhere" && $0.canStart })
        #expect(!films[0].takes(Preset.builtIn("gif")!.settings) && !films[0].takes(Preset.builtIn("under-10-mb")!.settings) && !films[0].takes(Preset.builtIn("every-frame")!.settings) && films[0].takes(Preset.builtIn("mp3")!.settings))
        #expect(!queue.canJoin(Set(films.map(\.id))))
        queue.apply(Preset.builtIn("gif")!, to: [films[0].id])
        #expect(films[0].presetID == "plays-everywhere")
        queue.show(nil, with: films[1].id)
        #expect(films[1].info?.kind == .audio && films[1].presetID == "mp3" && films[1].info?.video == nil)

        // The next launch still knows.
        let saved = try JSONDecoder().decode([SavedJob].self, from: JSONEncoder().encode(queue.unfinished))
        let later = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists)
        later.restore(saved)
        try await until { later.jobs.allSatisfy { $0.state != .reading } }
        #expect(later.jobs[0].info?.kind == .video && later.jobs[0].canStart)

        queue.start([films[0].id])
        try await until { films[0].hasEnded }
        guard case .done(let result) = films[0].state else { Issue.record("\(films[0].state)"); return }
        #expect(result.file.lastPathComponent == "a.mp4" && result.size == PixelSize(800, 600))
    }

    @Test func soundsSentWithAPictureStartAsFilms() async throws {
        for name in ["a.wav", "b.wav"] { try await makeTone(folder.file(name), seconds: 1) }
        try folder.write(Drawn.data(Drawn.photo(1, PixelSize(800, 600)), "public.png"), "cover.png")
        queue.presets[.video] = Preset.builtIn("mp3")
        let films = queue.add(["a.wav", "b.wav"].map(folder.file), origin: .quickAction, still: StillPicture(file: folder.file("cover.png"), size: PixelSize(800, 600)))
        try await until { films.allSatisfy(\.hasEnded) }
        #expect(folder.names.filter { $0.hasSuffix("mp4") } == ["a.mp4", "b.mp4"])
    }

    /// What is chosen in the panel counts, also for a file that was in the list with something else.
    @Test func whatIsChosenInFinderGoesBeforeWhatTheListSays() async throws {
        let listed = try await add(["a.wav"])
        #expect(listed[0].presetID == "mp3")
        let asked = queue.add([folder.file("a.wav")], preset: Preset.builtIn("flac"), origin: .quickAction)
        #expect(asked.map(\.id) == listed.map(\.id) && queue.jobs.count == 1)
        try await until { asked[0].hasEnded }
        #expect(folder.names.contains("a.flac") && !folder.names.contains("a.mp3"))
    }

    @Test func theDaysOfTheOriginalStayWhenThatIsAskedFor() async throws {
        let job = try await add(["a.wav"])[0], day = Date(timeIntervalSince1970: 1_400_000_000)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: job.source.path)
        queue.keepsDates = true
        queue.start()
        try await until { job.hasEnded }
        #expect(try FileManager.default.attributesOfItem(atPath: folder.file("a.mp3").path)[.modificationDate] as? Date == day)
    }
}
