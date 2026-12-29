import Foundation
import Testing
@testable import FormatChefCore

/// Films made from pictures and pictures taken out of films, as jobs of the queue.
@MainActor
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct PictureQueueTests {
    let folder: Folder
    let queue: ConversionQueue

    init() throws {
        folder = try Folder()
        queue = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists, lightLimit: 3)
    }

    private func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < end, "waited too long: \(queue.jobs.map(\.state))")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func draw(_ count: Int, in name: String = "Harbour", size: PixelSize = PixelSize(96, 64)) throws {
        for number in 1...count { try folder.write(try Drawn.data(Drawn.numbered(number, size)), name + "/IMG_\(number).jpg") }
    }

    private var listCount: Int { ((try? FileManager.default.contentsOfDirectory(atPath: folder.lists.folder.path)) ?? []).count }

    private func result(_ job: ConversionJob) -> ConversionResult? { if case .done(let result) = job.state { result } else { nil } }

    // MARK: - Pictures to a film

    @Test func aFolderIsOneJobAndBecomesOneFilm() async throws {
        try draw(12)
        let job = try #require(queue.makeFilm(from: [folder.file("Harbour")]))
        #expect(queue.jobs.map(\.id) == [job.id] && job.state == .reading && job.name == "Harbour")
        await queue.whenRead(job)
        #expect(job.canStart && job.pictureCount == 12 && job.presetID == "plays-everywhere" && listCount == 1)
        #expect(job.options.sequence?.pictures.cover.lastPathComponent == "IMG_1.jpg")
        queue.changeOptions(job.id) { $0.sequence?.settings.speed = .length(0.5) }
        #expect(job.info?.duration == 0.5 && job.info?.video?.frameRate == 24)
        queue.start()
        try await until { !queue.isWorking }
        let film = try #require(result(job), "\(job.state)")
        #expect(film.file.path == folder.file("Harbour.mp4").path)
        #expect(try await Film.numbers(film.file, PixelSize(96, 64)) == Array(1...12))
        queue.remove([job.id])
        try await until { listCount == 0 }
    }

    @Test func chosenPicturesBecomeAFilmInTheirPlaceAndComeApartAgain() async throws {
        try draw(4)
        try await makeTone(folder.file("a.wav"))
        try await makeTone(folder.file("z.wav"))
        let files = (1...4).map { folder.file("Harbour/IMG_\($0).jpg") }
        queue.add([folder.file("a.wav")] + files + [folder.file("z.wav")])
        try await until { !queue.jobs.contains { $0.state == .reading } }
        let pictures = Set(queue.jobs[1...4].map(\.id))
        #expect(queue.canMakeFilm(of: pictures) && !queue.canJoin(pictures))
        #expect(!queue.canMakeFilm(of: Set(queue.jobs.map(\.id))) && !queue.canMakeFilm(of: [queue.jobs[1].id]))
        let job = try #require(queue.makeFilm(of: pictures))
        await queue.whenRead(job)
        #expect(queue.jobs.map(\.name) == ["a.wav", "IMG", "z.wav"] && job.canStart && job.pictureCount == 4)
        // The first of them can be converted by itself all the same.
        let single = queue.add([files[0]])
        #expect(single.count == 1)
        queue.remove(Set(single.map(\.id)))

        let apart = await queue.separatePictures(job.id)
        #expect(queue.jobs.map(\.name) == ["a.wav", "IMG_1.jpg", "IMG_2.jpg", "IMG_3.jpg", "IMG_4.jpg", "z.wav"])
        try await until { apart.allSatisfy { $0.state == .ready } }
        #expect(apart.allSatisfy { $0.presetID == "jpeg" })
        try await until { listCount == 0 }
    }

    /// From Shortcuts nobody presses Convert, and everything is said beforehand.
    @Test func aFilmCanStartByItselfWithSettingsOfItsOwn() async throws {
        try draw(6)
        try FileManager.default.createDirectory(at: folder.file("out"), withIntermediateDirectories: true)
        var settings = SequenceSettings()
        settings.speed = .picturesPerSecond(12)
        let order = [4, 1, 6, 2]
        let job = try #require(queue.makeFilm(
            from: order.map { folder.file("Harbour/IMG_\($0).jpg") }, preset: Preset.builtIn("smaller"), settings: settings, keepsOrder: true, folder: folder.file("out"), origin: .shortcut))
        await queue.whenRead(job)
        #expect(job.presetID == "smaller" && queue.isWorking && queue.unfinished.isEmpty)
        try await until { !queue.isWorking }
        let film = try #require(result(job), "\(job.state)")
        #expect(film.file.path == folder.file("out/IMG.mp4").path && job.info?.video?.frameRate == 12)
        // Held to thirty frames a second, each picture two or three times.
        let numbers = try await Film.numbers(film.file, PixelSize(96, 64))
        #expect(numbers.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } } == order && numbers.count == 10)

        // A preset that was asked for is never replaced by another.
        let misfit = try #require(queue.makeFilm(from: [folder.file("Harbour")], preset: Preset.builtIn("under-10-mb"), origin: .shortcut))
        await queue.whenRead(misfit)
        #expect(misfit.presetID == "under-10-mb" && misfit.state == .ready && !misfit.fits && !queue.isWorking)
    }

    @Test func fewerThanTwoPicturesAreNoFilm() async throws {
        try draw(1, in: "One")
        try folder.write(Data("no".utf8), "None/notes.txt")
        try folder.write(Data("no".utf8), "Broken/1.jpg", "Broken/2.jpg")
        for (name, count) in [("One", 1), ("None", 0), ("Broken", 0)] {
            let job = try #require(queue.makeFilm(from: [folder.file(name)]))
            await queue.whenRead(job)
            #expect(job.state == .unusable(.tooFewPictures(count)) && !job.canStart)
        }
        #expect(listCount == 0 && queue.makeFilm(from: []) == nil)
        // A picture and the raw file beside it are one picture: both stay in the list.
        try draw(1, in: "Pair")
        try FileManager.default.copyItem(at: folder.file("Pair/IMG_1.jpg"), to: folder.file("Pair/IMG_1.dng"))
        queue.remove(Set(queue.jobs.map(\.id)))
        let pair = queue.add([folder.file("Pair/IMG_1.jpg"), folder.file("Pair/IMG_1.dng")])
        try await until { pair.allSatisfy { $0.state == .ready } }
        let film = try #require(queue.makeFilm(of: Set(pair.map(\.id))))
        await queue.whenRead(film)
        #expect(film.state == .unusable(.tooFewPictures(1)) && queue.jobs.count == 3)
    }

    @Test func takenOffTheListWhileItIsReadLeavesNothing() async throws {
        try draw(60)
        for wait in [0, 1, 3, 8, 20] {
            let job = try #require(queue.makeFilm(from: [folder.file("Harbour")]))
            try await Task.sleep(for: .milliseconds(wait))
            queue.remove([job.id])
            await queue.whenRead(job)
        }
        try await until { listCount == 0 }
        #expect(queue.jobs.isEmpty)
    }

    @Test func onlyPresetsForPicturesAreTakenAndLargeOnesStayWithin4K() async throws {
        try draw(3)
        try draw(2, in: "Large", size: PixelSize(4000, 3000))
        // What new films get may be nothing for pictures.
        queue.presets[.video] = Preset.builtIn("container-only")
        let small = try #require(queue.makeFilm(from: [folder.file("Harbour")])), large = try #require(queue.makeFilm(from: [folder.file("Large")]))
        await queue.whenRead(small)
        await queue.whenRead(large)
        #expect(small.presetID == "plays-everywhere" && small.settings.video.maxShortSide == nil)
        #expect(large.presetID == "plays-everywhere" && large.settings.video.maxShortSide == 2160)
        for id in ["container-only", "under-10-mb", "mp3", "jpeg"] { queue.apply(Preset.builtIn(id)!, to: [large.id]) }
        #expect(large.presetID == "plays-everywhere")
        queue.apply(Preset.builtIn("older-devices")!, to: [large.id])
        #expect(large.presetID == "older-devices" && large.settings.video.maxShortSide == 1080)
        // Neither cut nor joined with others.
        queue.assemble(large.id, from: [TimeRangeCut(start: 0, end: 0.01), TimeRangeCut(start: 0.02, end: 0.03)])
        #expect(large.options.parts == nil && queue.divide(large.id, into: [TimeRangeCut(start: 0, end: 0.01)]).isEmpty && !queue.canJoin([small.id, large.id]))
    }

    @Test func filmsStillToBeMadeComeBackAtTheNextLaunch() async throws {
        try draw(5)
        try draw(3, in: "Later")
        try draw(3, in: "Lost")
        let jobs = try ["Harbour", "Lost"].map { try #require(queue.makeFilm(from: [folder.file($0)])) }
        for job in jobs { await queue.whenRead(job) }
        queue.changeOptions(jobs[0].id) { $0.sequence?.settings.order = .dateTaken; $0.sequence?.settings.smoothsBrightness = true }
        _ = queue.makeFilm(from: [folder.file("Later")])
        let saved = try JSONDecoder().decode([SavedJob].self, from: JSONEncoder().encode(queue.unfinished))
        #expect(saved == queue.unfinished && saved.map { $0.chosen != nil } == [false, false, true])
        folder.lists.remove(jobs[1].options.sequence!.pictures.id)
        try folder.lists.write(SequenceList(folder: folder.url, entries: []), for: UUID())
        await queue.shutDown()

        let next = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists)
        next.restore(saved)
        await next.whenRead(next.jobs[2])
        #expect(next.jobs.map(\.name) == ["Harbour", "Lost", "Later"] && next.jobs[0].options == jobs[0].options)
        #expect(next.jobs[0].canStart && next.jobs[0].pictureCount == 5 && next.jobs[1].state == .unusable(.sourceMissing) && next.jobs[2].pictureCount == 3)
        // The list nobody has any more is gone.
        #expect(listCount == 2)
        next.start([next.jobs[0].id])
        while next.isWorking { try await Task.sleep(for: .milliseconds(20)) }
        #expect(result(next.jobs[0]) != nil)
    }

    // MARK: - A film to pictures

    private func film(_ name: String, size: String = "320x180", seconds: Double = 2) async throws -> ConversionJob {
        try await makeClip(folder.file(name), size: size, seconds: seconds)
        let job = queue.add([folder.file(name)])[0]
        try await until { job.state == .ready }
        return job
    }

    private func frames(_ mode: FrameSettings.Mode, _ format: OutputFormat = .png) -> ConversionSettings { ConversionSettings(format: format, frames: FrameSettings(mode: mode)) }

    @Test func howManyPicturesIsToldBeforeAndTrueAfter() async throws {
        let job = try await film("100 % Harbour.mp4")
        queue.apply(Preset(id: "mine", name: "", settings: frames(.oneIn(10))), to: [job.id])
        // Known before anything was tried.
        #expect(job.pictureCount == 6 && job.frames == nil && job.fits)
        try await until { job.frames != nil }
        #expect(job.frames?.files == 6 && job.estimate == job.frames?.bytes && job.freeBytes ?? 0 > 0 && !job.lacksRoom && !job.needsConfirmation)
        let names = try #require(queue.names(of: job, template: .standard))
        #expect(names == ("100 % Harbour", "100 % Harbour-0001.png", "100 % Harbour-0006.png"))
        queue.change([job.id]) { $0.video.rotation = 90 }
        #expect(job.frames == nil && queue.names(of: job, template: NameTemplate("{name} {size}"))?.folder == "100 % Harbour 180x320")
        queue.start()
        try await until { !queue.isWorking }
        let done = try #require(result(job), "\(job.state)")
        #expect(done.pictureCount == 6 && done.size == PixelSize(180, 320))
        #expect(try FileManager.default.contentsOfDirectory(atPath: done.file.path).sorted().last == names.last)
        #expect(ImageConverter.inspect(done.file.appendingPathComponent(names.first))?.imageSize == PixelSize(180, 320))
        // Only the film itself can tell.
        queue.change([job.id]) { $0.frames?.mode = .scenes(0.3) }
        #expect(job.pictureCount == nil && queue.names(of: job, template: .standard)?.last == nil)
    }

    @Test func aDiskWithoutTheRoomKeepsItFromStarting() async throws {
        let job = try await film("a.mp4")
        queue.apply(Preset(id: "mine", name: "", settings: frames(.every)), to: [job.id])
        try await until { job.frames != nil }
        job.freeBytes = 1000
        #expect(job.lacksRoom && !job.canStart && queue.startable.isEmpty)
        queue.start([job.id])
        #expect(job.state == .ready)
        queue.measureRoom()
        try await until { job.canStart }
    }

    @Test func thousandsOfPicturesWaitForSomebodyToAgree() async throws {
        let job = try await film("Long.mp4", size: "64x64", seconds: 170)
        let mine = Preset(id: "mine", name: "", settings: frames(.every, .jpeg))
        queue.apply(mine, to: [job.id])
        var asked: [UUID] = []
        queue.onNeedsConfirmation = { asked.append($0.id) }
        // Started before there was time to count them.
        queue.start()
        #expect(job.state == .running)
        try await until { !queue.isWorking }
        #expect(job.state == .ready && job.needsConfirmation && job.frames?.files == 5100 && job.canStart && asked == [job.id])
        #expect(folder.names == ["Long.mp4"])
        queue.start()
        #expect(!queue.isWorking)

        // From a watched folder it waits just the same.
        try await makeTone(folder.file("Long.wav"))
        try FileManager.default.createDirectory(at: folder.file("out"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.file("Long.mp4"), to: folder.file("New.mp4"))
        let new = queue.add([folder.file("New.mp4")], preset: mine, folder: folder.file("out"), origin: .watchedFolder)[0]
        try await until { new.needsConfirmation && new.state == .ready }
        #expect(asked == [job.id, new.id])
        queue.confirm(new.id)
        queue.start()
        #expect(job.state == .ready && new.state == .running)
        try await until { !queue.isWorking }
        #expect(result(new)?.pictureCount == 5100)
        // Something else is wanted now: that hasn't been agreed to.
        queue.change([new.id]) { $0.image.quality = 90 }
        try await until { new.frames != nil }
        #expect(new.needsConfirmation)
    }

    @Test func joinedFilmsGiveNoPictures() async throws {
        let jobs = [try await film("a.mp4"), try await film("b.mp4")]
        let joined = try #require(queue.join(Set(jobs.map(\.id))))
        queue.apply(Preset(id: "mine", name: "", settings: frames(.every)), to: [joined.id])
        #expect(joined.fits && joined.presetID == "plays-everywhere" && !joined.takes(frames(.every)))
    }
}
