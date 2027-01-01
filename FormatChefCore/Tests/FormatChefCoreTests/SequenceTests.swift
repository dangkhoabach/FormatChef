import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// A small picture, with the time it was taken where one is given.
private func picture(_ type: UTType = .jpeg, _ size: PixelSize = PixelSize(64, 48), taken: String? = nil, fraction: String? = nil, orientation: Int = 1) throws -> Data {
    let context = try #require(CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    var exif: [CFString: Any] = [:]
    exif[kCGImagePropertyExifDateTimeOriginal] = taken
    exif[kCGImagePropertyExifSubsecTimeOriginal] = fraction
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyExifDictionary: exif, kCGImagePropertyOrientation: orientation] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

struct SequenceScannerTests {
    private func missing(_ names: [String]) -> [String] {
        SequenceScanner.missing(names.map { URL(fileURLWithPath: "/pictures/\($0).jpg") }).first
    }

    // MARK: - Which files, in which order

    @Test func picturesAreInTheOrderFinderShowsThem() throws {
        let folder = try Folder(), data = Data("a picture, by its name".utf8)
        let names = ["50% & more/Ảnh 2.heic", "50% & more/Ảnh 10.heic", "100CANON/IMG_9998.JPG", "100CANON/IMG_9999.JPG", "101CANON/IMG_0001.JPG", "a1.png", "a2.png", "a10.png"]
        try folder.write(data, names.shuffled())
        let listing = SequenceScanner.list([folder.url])
        let found = listing.files.map { $0.url.path.components(separatedBy: folder.url.lastPathComponent + "/")[1].precomposedStringWithCanonicalMapping }
        #expect(found == names.map(\.precomposedStringWithCanonicalMapping))
        #expect(listing.name == folder.url.lastPathComponent && listing.source.path == folder.url.path)
    }

    @Test func onlyPicturesAreTakenAndTheRestIsCounted() throws {
        let folder = try Folder()
        try folder.write(Data("x".utf8), "a1.jpg", "a2.webp", "a3.jxl", "a4.avif", "a5.TIF", "a1.mov", "a1.aae", "a1.xmp", "drawing.svg", "text.pdf", "noextension", ".hidden.jpg", "Some.app/icon.png")
        let listing = SequenceScanner.list([folder.url])
        #expect(listing.files.map(\.url.lastPathComponent) == ["a1.jpg", "a2.webp", "a3.jxl", "a4.avif", "a5.TIF"] && listing.otherFiles == 6)
    }

    @Test func filesChosenOneByOneAreTakenOnceAndNamedByWhatTheyShare() throws {
        let folder = try Folder()
        try folder.write(Data("x".utf8), "Beach_010.jpg", "Beach_009.jpg", "001.jpg", "002.jpg")
        let beach = SequenceScanner.list(["Beach_010.jpg", "Beach_009.jpg", "Beach_010.jpg"].map(folder.file))
        #expect(beach.files.map(\.url.lastPathComponent) == ["Beach_009.jpg", "Beach_010.jpg"] && beach.name == "Beach" && beach.source.lastPathComponent == "Beach_009.jpg")
        #expect(SequenceScanner.list(["001.jpg", "002.jpg"].map(folder.file)).name == folder.url.lastPathComponent)
        #expect(SequenceScanner.list([]).count == 0 && SequenceScanner.list([folder.file("gone")]).count == 0)
    }

    /// From Shortcuts, where they may have been sorted by anything; a raw file goes where its picture is.
    @Test func whatWasChosenCanKeepItsOrder() throws {
        let folder = try Folder()
        try folder.write(Data("x".utf8), "b/10.jpg", "b/2.jpg", "a/9.jpg", "z.jpg", "c.jpg", "z.dng", "y.dng")
        let chosen = ["z.dng", "z.jpg", "b", "y.dng", "c.jpg", "a"].map(folder.file)
        let kept = SequenceScanner.list(chosen, keepsOrder: true)
        #expect(kept.files.map(\.url.lastPathComponent) == ["z.jpg", "2.jpg", "10.jpg", "y.dng", "c.jpg", "9.jpg"] && kept.files[0].raw?.lastPathComponent == "z.dng")
        #expect(SequenceScanner.list(chosen).files.map(\.url.lastPathComponent) == ["9.jpg", "2.jpg", "10.jpg", "c.jpg", "y.dng", "z.jpg"])
    }

    @Test func aRawFileBesideItsPictureIsNotAPictureOfItsOwn() async throws {
        let folder = try Folder(), raw = Data("a raw file".utf8), data = try picture()
        try folder.write(data, "IMG_1.JPG", "IMG_2.JPG", "other/IMG_3.JPG")
        try folder.write(raw, "IMG_1.CR3", "IMG_2.cr3", "IMG_3.CR3")
        let listing = SequenceScanner.list([folder.url])
        // The one in another folder is another picture.
        #expect(listing.files.map(\.url.lastPathComponent) == ["IMG_1.JPG", "IMG_2.JPG", "IMG_3.CR3", "IMG_3.JPG"] && listing.otherFiles == 0)
        let (sequence, list) = try #require(try await SequenceScanner.read(listing))
        #expect(sequence.rawCount == 2 && sequence.bytes == Int64(3 * data.count + raw.count) && sequence.rawBytes == Int64(3 * raw.count + data.count))
        var settings = SequenceSettings()
        #expect(list.files(settings).map(\.lastPathComponent) == ["IMG_1.JPG", "IMG_2.JPG", "IMG_3.CR3", "IMG_3.JPG"])
        settings.usesRaw = true
        #expect(list.files(settings).map(\.lastPathComponent) == ["IMG_1.CR3", "IMG_2.cr3", "IMG_3.CR3", "IMG_3.JPG"])
    }

    // MARK: - Numbers that are missing

    @Test func missingNumbersAreNamedAsTheFilesAre() {
        #expect(missing(["IMG_0001", "IMG_0002", "IMG_0005"]) == ["0003", "0004"])
        #expect(missing(["a 8 (edited)", "a 9 (edited)", "a 11 (edited)"]) == ["10"])
        // The number that counts is not always the last one.
        #expect(missing(["0001_4K", "0002_4K", "0004_4K"]) == ["0003"])
        // Every tenth frame of an animation, one of them gone.
        #expect(missing(["f0010", "f0020", "f0040", "f0050"]) == ["0030"])
        let many = SequenceScanner.missing([1, 2, 3, 4, 5, 48].map { URL(fileURLWithPath: "/a/IMG_\($0).jpg") })
        #expect(many.count == 42 && many.first == (6...15).map(String.init))
    }

    /// Fifty sequences with holes at random: exactly those are found.
    @Test func everyHoleIsFoundAndNoOther() {
        var random = Seeded(state: 20_261_229)
        let forms: [(String, String, Int)] = [("IMG_", "", 4), ("", "", 0), ("Take 2 - ", "", 3), ("Ảnh 50% ", " (sửa)", 0), ("render.", "_v3", 6)]
        for round in 0..<50 {
            let (prefix, suffix, width) = forms[round % forms.count]
            let start = Int.random(in: 0...900, using: &random), count = Int.random(in: 20...400, using: &random)
            let all = Array(start..<(start + count))
            // Two neighbours stay, so that the numbers are seen to go up by one.
            let holes = Set(all.dropFirst(2).dropLast().shuffled(using: &random).prefix(Int.random(in: 0...(count / 4), using: &random)))
            func text(_ number: Int) -> String { String(repeating: "0", count: max(0, width - String(number).count)) + String(number) }
            let files = all.filter { !holes.contains($0) }.shuffled(using: &random).map { URL(fileURLWithPath: "/a/\(prefix)\(text($0))\(suffix).png") }
            let found = SequenceScanner.missing(files)
            #expect(found.count == holes.count && found.first == holes.sorted().prefix(10).map(text), "round \(round)")
        }
    }

    @Test(arguments: [
        ["beach", "sunset", "boat"], ["IMG_0001", "Beach 5", "IMG_0009"], ["one"], ["IMG_1"], [],
        // Two numbers that change, the time of day in three ways, days, and numbers given out at random.
        ["s1e1", "s1e2", "s2e5"], ["20261229_083005", "20261229_083010", "20261229_083016"], ["PXL_20261229_083005123", "PXL_20261229_083010456"],
        ["Screenshot 2026-12-29 at 08.30.05", "Screenshot 2026-12-29 at 08.30.06", "Screenshot 2026-12-29 at 08.30.45"],
        ["2026-12-29 08-30", "2026-12-29 08-31", "2026-12-29 08-59"], ["20261230", "20261231", "20270102"], ["20261229083005", "20261229083006", "20261229083059"],
        ["photo-58213", "photo-1022", "photo-99120"], ["1735432100123", "1735432101127", "1735432199001"], ["99999999999999999999991", "99999999999999999999995"],
    ])
    func namesThatAreNotCountedMissNothing(names: [String]) {
        #expect(missing(names).isEmpty)
    }

    @Test func aCounterAfterADateIsStillACounter() {
        #expect(missing(["2026-12-29-01", "2026-12-29-02", "2026-12-29-04"]) == ["03"])
        #expect(missing((1...99).filter { $0 != 70 }.map { "20261229_" + String(format: "%06d", $0) }) == ["000070"])
    }

    @Test func eachFolderCountsForItself() {
        let files = ["100/IMG_9998", "100/IMG_9999", "101/IMG_0001", "101/IMG_0003", "101/IMG_0004", "notes/cover"].map { URL(fileURLWithPath: "/card/\($0).jpg") }
        #expect(SequenceScanner.missing(files).first == ["0002"])
    }

    // MARK: - What the pictures say

    @Test func byTheTimeTheyWereTaken() async throws {
        let folder = try Folder(), noon = "2026:12:29 12:00:00"
        try folder.write(try picture(taken: "2026:12:29 12:00:01"), "a1.jpg")
        try folder.write(try picture(.png, PixelSize(40, 40), taken: noon, fraction: "75"), "a2.png")
        try folder.write(try picture(.heic, taken: noon, fraction: "5", orientation: 6), "a3.heic")
        // The same moment as the one before: the name decides.
        try folder.write(try picture(taken: "2026:12:29 12:00:01"), "a4.jpg")
        let (sequence, list) = try #require(try await SequenceScanner.read(SequenceScanner.list([folder.url])))
        var settings = SequenceSettings()
        settings.order = .dateTaken
        #expect(list.files(settings).map(\.lastPathComponent) == ["a3.heic", "a2.png", "a1.jpg", "a4.jpg"])
        #expect(sequence.undated == 0 && sequence.byDate == .init(first: "a3.heic", last: "a4.jpg", size: PixelSize(48, 64)))
        #expect(sequence.byName == .init(first: "a1.jpg", last: "a4.jpg", size: PixelSize(64, 48)) && sequence.shapes == [133: 2, 100: 1, 75: 1])

        // One that doesn't say, and the two ways are not mixed.
        try folder.write(try picture(taken: "0000:00:00 00:00:00"), "a0.jpg")
        let (undated, names) = try #require(try await SequenceScanner.read(SequenceScanner.list([folder.url])))
        #expect(undated.undated == 1 && undated.byDate == nil && undated.span(.dateTaken) == undated.byName)
        #expect(names.files(settings).map(\.lastPathComponent) == ["a0.jpg", "a1.jpg", "a2.png", "a3.heic", "a4.jpg"])
    }

    @Test func picturesThatCannotBeReadAreNamed() async throws {
        let folder = try Folder()
        try folder.write(Data("no picture".utf8), "a1.jpg", "a3.jpg")
        #expect(try await SequenceScanner.read(SequenceScanner.list([folder.url])) == nil)
        #expect(try await SequenceScanner.read(SequenceScanner.list([])) == nil)
        try folder.write(try picture(), "a2.jpg", "a4.jpg")
        let (sequence, list) = try #require(try await SequenceScanner.read(SequenceScanner.list([folder.url])))
        // They stay in the list: a film is not made without them behind anybody's back.
        #expect(sequence.count == 4 && sequence.unreadable.first == ["a1.jpg", "a3.jpg"] && sequence.byName.size == PixelSize(64, 48) && list.files(SequenceSettings()).count == 4)
    }

    @Test func theFilesAreOnlyRead() async throws {
        let folder = try Folder()
        try folder.write(try picture(taken: "2026:12:29 12:00:00"), "a1.jpg", "a2.jpg")
        func state() throws -> [String] {
            try folder.names.map { name in
                let path = folder.file(name).path, attributes = try FileManager.default.attributesOfItem(atPath: path)
                return "\(name) \(attributes[.modificationDate]!) \(try Data(contentsOf: folder.file(name)).hashValue) \(listxattr(path, nil, 0, 0))"
            }
        }
        let before = try state()
        _ = try await SequenceScanner.read(SequenceScanner.list([folder.url]))
        #expect(try state() == before)
    }

    @Test func readingStopsWhenItIsNoLongerWanted() async throws {
        let folder = try Folder()
        try folder.write(try picture(), (1...200).map { "a\($0).jpg" })
        let listing = SequenceScanner.list([folder.url])
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await SequenceScanner.read(listing)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    /// Ten thousand pictures: in the list within half a second, everything known about them within two.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PERFORMANCE"] != nil))
    func tenThousandPictures() async throws {
        let folder = try Folder(), data = try picture(.jpeg, PixelSize(400, 300), taken: "2026:12:29 12:00:00")
        try folder.write(data, (0..<10_000).map { "\(100 + $0 / 1000)CANON/IMG_\(String(format: "%04d", $0 % 10_000)).JPG" })
        let clock = ContinuousClock()
        for _ in 0..<3 {
            var listing: SequenceScanner.Listing?, result: (sequence: PictureSequence, list: SequenceList)?
            let listed = clock.measure { listing = SequenceScanner.list([folder.url]) }
            let read = try await clock.measure { result = try await SequenceScanner.read(listing!) }
            var written = Duration.zero, bytes = 0
            if let result {
                let lists = SequenceLists(folder: folder.file(".lists"))
                written = try clock.measure { try lists.write(result.list, for: result.sequence.id) }
                bytes = try JSONEncoder().encode(result.list).count
            }
            print("PERFORMANCE listed \(listed), read \(read), written \(written), \(bytes) bytes")
            #expect(result?.sequence.count == 10_000 && listed < .seconds(0.5) && read < .seconds(2) && bytes < 1_000_000)
        }
    }
}

struct SequenceModelTests {
    private func sequence(_ size: PixelSize = PixelSize(4000, 3000), count: Int = 1000) -> PictureSequence {
        PictureSequence(
            id: UUID(), source: URL(fileURLWithPath: "/a"), cover: URL(fileURLWithPath: "/a/1.jpg"), name: "a", count: count, bytes: 5000, rawBytes: 25_000,
            byName: .init(first: "1.jpg", last: "9.jpg", size: size, rawSize: PixelSize(6000, 4000)), byDate: nil, undated: 0, shapes: [133: count],
            missing: .init(), unreadable: .init(), rawCount: 0, otherFiles: 0
        )
    }

    @Test func threeWaysToSayHowFast() {
        var settings = SequenceSettings()
        #expect(settings.picturesPerSecond(900) == 30 && settings.duration(900) == 30)
        settings.speed = .secondsPerPicture(2)
        #expect(settings.picturesPerSecond(10) == 0.5 && settings.duration(10) == 20)
        settings.speed = .length(50)
        #expect(settings.picturesPerSecond(1000) == 20 && settings.duration(1000) == 50)
        // No picture is left out to get there.
        settings.speed = .length(1)
        #expect(settings.picturesPerSecond(1000) == 60 && abs(settings.duration(1000) - 16.67) < 0.01)
        for speed in [SequenceSettings.Speed.length(0), .secondsPerPicture(0), .picturesPerSecond(500)] {
            settings.speed = speed
            #expect(settings.picturesPerSecond(1000) == 60)
        }
    }

    @Test func theFrameIsNeverLargerThanTheFirstPicture() {
        func size(_ shape: SequenceSettings.Shape, _ first: PixelSize = PixelSize(4000, 3000)) -> PixelSize {
            var options = SequenceOptions(pictures: sequence(first))
            options.settings.shape = shape
            return options.frameSize
        }
        #expect(size(.firstPicture) == PixelSize(4000, 3000) && size(.wide) == PixelSize(4000, 2250) && size(.tall) == PixelSize(1688, 3000) && size(.square) == PixelSize(3000, 3000))
        #expect(size(.wide, PixelSize(3000, 4000)) == PixelSize(3000, 1688) && size(.tall, PixelSize(1, 1)) == PixelSize(1, 1))
    }

    @Test func picturesFitWhatMakesAFilmOfThem() {
        var options = SequenceOptions(pictures: sequence())
        let info = MediaInfo.sequence(options)
        #expect(info.pictureCount == 1000 && info.video?.size == PixelSize(4000, 3000) && info.video?.frameRate == 30 && info.fileSize == 5000 && abs(info.duration! - 33.33) < 0.01)
        let fitting = Preset.builtIn.filter { $0.settings.accepts(info) }.map(\.id)
        #expect(fitting == ["plays-everywhere", "smaller", "smallest", "older-devices", "editing", "transparent", "web", "transparent-web", "avi", "ts", "gif", "animated-webp", "apng"])
        options.settings.usesRaw = true
        #expect(MediaInfo.sequence(options).fileSize == 25_000 && MediaInfo.sequence(options).video?.size == PixelSize(6000, 4000))
    }

    @Test func framesAreTakenOutOfFilmsOnly() {
        var settings = ConversionSettings(format: .png)
        #expect(settings.accepts(MediaInfo(kind: .image)) && !settings.accepts(.film()))
        settings.frames = FrameSettings(mode: .oneIn(10))
        #expect(settings.accepts(.film()) && !settings.accepts(MediaInfo(kind: .image)) && !settings.accepts(MediaInfo(kind: .audio, audio: [AudioStream(codec: "mp3")])))
        #expect(!settings.accepts(.sequence(SequenceOptions(pictures: sequence()))))
        // What is chosen for pictures means nothing for a film.
        settings.setFormat(.mp4)
        #expect(settings.accepts(.film()))
    }

    // MARK: - Written down

    @Test func theListComesBackAndIsTakenAwayWithItsSequence() throws {
        let folder = try Folder(), lists = SequenceLists(folder: folder.file("Sequences")), kept = UUID(), gone = UUID()
        let list = SequenceList(folder: URL(fileURLWithPath: "/a b/50%"), entries: [.init(path: "Ảnh/1.jpg", raw: "Ảnh/1.CR3", taken: "2026:12:29 12:00:00."), .init(path: "2.jpg")])
        #expect(lists.read(kept) == nil)
        lists.keepOnly([])
        try lists.write(list, for: kept)
        try lists.write(list, for: gone)
        try Data("mine".utf8).write(to: folder.file("Sequences/notes.json"))
        lists.keepOnly([kept])
        #expect(lists.read(kept) == list && lists.read(gone) == nil && FileManager.default.fileExists(atPath: folder.file("Sequences/notes.json").path))
        #expect(lists.read(kept)?.files(SequenceSettings()).map(\.path) == ["/a b/50%/Ảnh/1.jpg", "/a b/50%/2.jpg"])
        try Data("{".utf8).write(to: folder.file("Sequences/\(kept.uuidString).json"))
        #expect(lists.read(kept) == nil)
    }

    @Test func theQueueKeepsASequence() throws {
        var options = FileOptions()
        options.sequence = SequenceOptions(pictures: sequence())
        options.sequence?.settings.speed = .length(12.5)
        let frames = ConversionSettings(format: .jpeg, frames: FrameSettings(mode: .scenes(0.3)))
        let job = SavedJob(source: URL(fileURLWithPath: "/a"), presetID: nil, settings: frames, options: options, origin: .user, folder: nil)
        let data = try JSONEncoder().encode(job)
        // However many pictures: only what there is to say about them.
        let restored = try JSONDecoder().decode(SavedJob.self, from: data)
        #expect(restored == job && data.count < 2000)
    }

    /// Written by 1.1.0. What has no sequence and no frames in it is still written the same, so that 1.1.0 could read it too.
    @Test func whatTheVersionBeforeWroteIsStillRead() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let queue = #"[{"options":{"audio":{"track":{"_0":1}},"crop":{"height":1,"width":0.5,"x":0,"y":0},"cut":{"end":2.5,"mode":"exact","start":1},"joined":[{"info":{"audio":[{"bitDepth":16,"bitRate":128000,"channels":2,"codec":"aac","index":1,"sampleRate":48000}],"duration":60,"fileSize":60000000,"formatName":"","kind":"video","startTime":0,"subtitles":[],"video":{"bitDepth":8,"codec":"h264","frameRate":30,"hasSquarePixels":true,"index":0,"isInterlaced":false,"pixelFormat":"yuv420p","rotation":0,"size":{"height":1080,"width":1920}}},"source":"file:///a/b.mov"}]},"origin":"user","presetID":"smaller","settings":{"animation":{"frameRate":12,"maxLongSide":480},"audio":{"bitRate":160},"format":"mp4","image":{"keepsMetadata":true,"quality":80,"resize":{"original":{}}},"video":{"codec":"hevc","keepsHDR":true,"keepsMatchingVideo":false,"rate":{"quality":{"_0":"standard"}},"rotation":0}},"source":"file:///a/b.mov"}]"#
        let jobs = try JSONDecoder().decode([SavedJob].self, from: Data(queue.utf8))
        let written = String(decoding: try encoder.encode(jobs), as: UTF8.self)
        #expect(jobs[0].settings == Preset.builtIn("smaller")?.settings && jobs[0].options.joined[0].info == .film() && jobs[0].options.sequence == nil)
        #expect(written == queue)

        let own = #"{"id":"mine","name":"Mine","settings":{"animation":{"frameRate":12,"maxLongSide":480},"audio":{"bitRate":128},"format":"mp4","image":{"keepsMetadata":true,"quality":80,"resize":{"original":{}}},"video":{"codec":"h264","keepsHDR":false,"keepsMatchingVideo":false,"rate":{"targetSize":{"_0":25000000}},"rotation":0}}}"#
        let preset = try JSONDecoder().decode(Preset.self, from: Data(own.utf8))
        let rewritten = String(decoding: try encoder.encode(preset), as: UTF8.self)
        #expect(preset.settings == Preset.builtIn("under-25-mb")?.settings && rewritten == own)
    }
}
