import Foundation
import Testing
@testable import FormatChefCore

struct OutputPlacementTests {
    @Test func namesCountUpAndNothingIsReplaced() throws {
        let folder = try Folder()
        for number in 1...3 {
            let temporary = OutputPlacement.temporaryURL(in: folder.url)
            try Data("\(number)".utf8).write(to: temporary)
            _ = try OutputPlacement.place(temporary, base: "Phim Tết", fileExtension: "mp4", folder: folder.url)
        }
        #expect(folder.names == ["Phim Tết 2.mp4", "Phim Tết 3.mp4", "Phim Tết.mp4"].sorted())
        #expect(try String(contentsOf: folder.file("Phim Tết.mp4"), encoding: .utf8) == "1")
        #expect(OutputPlacement.freeURL(base: "Phim Tết", fileExtension: "mp4", folder: folder.url).lastPathComponent == "Phim Tết 4.mp4")
    }

    @Test func aLinkThatLeadsNowhereStillHoldsItsName() throws {
        let folder = try Folder()
        try FileManager.default.createSymbolicLink(atPath: folder.file("a.mp4").path, withDestinationPath: "/nowhere")
        #expect(OutputPlacement.freeURL(base: "a", fileExtension: "mp4", folder: folder.url).lastPathComponent == "a 2.mp4")
    }

    @Test func leftoversAreRemovedOnlyWhenTheyAreOurs() throws {
        let folder = try Folder()
        let list = folder.file("temporary.json")
        let ours = OutputPlacement.temporaryURL(in: folder.url), notListed = OutputPlacement.temporaryURL(in: folder.url), film = folder.file("film.mp4")
        for file in [ours, notListed, film] { try Data("x".utf8).write(to: file) }
        // A list that was tampered with must not turn into a way to delete files.
        try JSONEncoder().encode([ours.path, film.path]).write(to: list)
        TemporaryFiles(list: list).removeLeftovers()
        #expect(folder.names == [notListed.lastPathComponent, "film.mp4"])
        TemporaryFiles(list: list).removeLeftovers()
        #expect(folder.names.count == 2)
    }
}

struct TargetSizeTests {
    @Test(arguments: [VideoCodec.h264, .hevc, .av1], [1.0, 20, 600, 7200])
    func theBudgetNeverGoesOverTheTarget(codec: VideoCodec, duration: Double) {
        for megabytes in [1, 5, 25, 100] as [Int64] {
            let bytes = megabytes * 1_000_000
            guard let budget = TargetSize.budget(bytes: bytes, duration: duration, hasAudio: true, audioKilobits: 128, codec: codec) else { continue }
            #expect(budget.video >= TargetSize.leastBitRate && budget.audioKilobits >= 32)
            #expect(Double(budget.video + budget.audioKilobits * 1000) * duration / 8 < Double(bytes))
        }
    }

    @Test func aTargetTooSmallForAnyPictureIsRefused() {
        #expect(TargetSize.budget(bytes: 10_000_000, duration: 7200, hasAudio: true, audioKilobits: 128, codec: .h264) == nil)
        #expect(TargetSize.budget(bytes: 0, duration: 10, hasAudio: false, audioKilobits: 128, codec: .h264) == nil)
    }

    @Test func theSoundGivesWayWhenThereIsLittleRoom() throws {
        let roomy = try #require(TargetSize.budget(bytes: 25_000_000, duration: 60, hasAudio: true, audioKilobits: 128, codec: .h264))
        let tight = try #require(TargetSize.budget(bytes: 5_000_000, duration: 120, hasAudio: true, audioKilobits: 128, codec: .h264))
        #expect(roomy.audioKilobits == 128 && tight.audioKilobits == 48)
        #expect(try #require(TargetSize.budget(bytes: 5_000_000, duration: 120, hasAudio: false, audioKilobits: 128, codec: .h264)).audioKilobits == 0)
    }

    @Test func aSmallerRateMeansASmallerPicture() {
        let size = PixelSize(1920, 1080)
        #expect(TargetSize.candidates(size: size, maxShortSide: nil, frameRate: 30, videoBitRate: 8_000_000, codec: .h264).first! == nil)
        #expect(TargetSize.candidates(size: size, maxShortSide: nil, frameRate: 30, videoBitRate: 600_000, codec: .h264) == [720, 540, 360, 240])
        // Always something to try.
        #expect(TargetSize.candidates(size: size, maxShortSide: nil, frameRate: 30, videoBitRate: 40_000, codec: .h264) == [240])
        #expect(TargetSize.candidates(size: PixelSize(320, 180), maxShortSide: nil, frameRate: 30, videoBitRate: 40_000, codec: .h264) == [nil])
        #expect(TargetSize.candidates(size: size, maxShortSide: 540, frameRate: 30, videoBitRate: 9_000_000, codec: .h264) == [540, 360, 240])
    }

    @Test func samplesLieInsideTheFile() {
        #expect(TargetSize.samplePoints(duration: 5) == [0])
        #expect(TargetSize.samplePoints(duration: 60).allSatisfy { $0 > 0 && $0 + 2 < 60 })
    }
}

struct PresetTests {
    @Test func presetsSurviveTheirFile() throws {
        let own = Preset(name: "Của tôi", settings: ConversionSettings(format: .webm, video: VideoSettings(codec: .av1, rate: .targetSize(12_000_000), maxShortSide: 720)))
        let file = PresetFile(presets: [own])
        #expect(try PresetFile.decoded(from: file.encoded()) == file)
        #expect(!own.isBuiltIn && Preset.builtIn.allSatisfy(\.isBuiltIn))
        #expect(Set(Preset.builtIn.map(\.id)).count == Preset.builtIn.count)
    }

    @Test func aFileFromTheFutureOrFromElsewhereIsRefused() throws {
        #expect(throws: PresetFile.ReadError.newerVersion) { try PresetFile.decoded(from: Data(#"{"version":99,"presets":[{"new":1}]}"#.utf8)) }
        #expect(throws: PresetFile.ReadError.notPresets) { try PresetFile.decoded(from: Data("[]".utf8)) }
        #expect(throws: PresetFile.ReadError.notPresets) { try PresetFile.decoded(from: Data(#"{"version":1,"presets":[{"id":"x"}]}"#.utf8)) }
    }

    @Test func thePresetForEachKindFitsIt() {
        #expect(Preset.initial(for: .image).settings.format.accepts(MediaInfo(kind: .image)))
        #expect(Preset.initial(for: .video).settings.format.accepts(.film()))
        #expect(Preset.initial(for: .audio).settings.format.accepts(MediaInfo(kind: .audio, audio: [AudioStream(codec: "mp3")])))
    }
}

struct SubtitleFileTests {
    @Test func oldEncodingsBecomeUTF8() throws {
        let text = "1\n00:00:01,000 --> 00:00:02,000\nXin chào các bạn, hôm nay trời đẹp quá\n"
        #expect(SubtitleFile.text(from: Data(text.utf8)) == text)
        #expect(SubtitleFile.text(from: Data([0xEF, 0xBB, 0xBF] + text.utf8)) == text)
        #expect(SubtitleFile.text(from: try #require(text.data(using: .utf16))) == text)
    }

    /// Windows wrote Vietnamese with most tones as bytes of their own, which in the West are letters. Two lines are enough to tell.
    @Test func shortVietnameseOfWindowsIsNotTakenForWestern() throws {
        let vietnamese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsVietnamese.rawValue)))
        func file(_ lines: String...) -> String { lines.enumerated().map { "\($0 + 1)\n00:00:0\($0 + 1),000 --> 00:00:0\($0 + 1),900\n\($1)\n" }.joined(separator: "\n") }
        for text in [file("Xin chào thế giới", "<i>Dòng thứ hai</i>"), file("Được."), file("Không!", "Ở đâu?"), file("Tôi không biết nữa"), file("Cảm ơn bạn rất nhiều", "Hẹn gặp lại", "Tạm biệt")] {
            // As the keyboard of Windows wrote it, each tone by itself, and as programs did that made such files from others.
            for typed in [true, false] {
                let read = SubtitleFile.text(from: try #require(Self.windows(text, vietnamese, typed: typed)))
                #expect(read == text && read.unicodeScalars.elementsEqual(text.precomposedStringWithCanonicalMapping.unicodeScalars), "\(text) \(typed)")
            }
        }
        // The same bytes in the languages of the West stay what they are.
        for text in [file("Non si può.", "Ciò non è così"), file("Não, obrigado.", "As informações estão aqui"), file("Où est la bibliothèque ?", "Ça va très bien"), file("Grüße aus Köln", "Das weiß ich nicht")] {
            #expect(SubtitleFile.text(from: try #require(text.data(using: .windowsCP1252))) == text, "\(text)")
        }
        // Icelandic has the same bytes as Vietnamese, but not where a tone could lie.
        #expect(!SubtitleFile.isVietnamese(try #require("Það er gott\nÞetta er maður, ýmist".data(using: .windowsCP1252))))
    }

    /// The vowel with its circumflex, breve or horn as one byte, and the tone behind it; `typed` also where Windows has one byte for both, as in à.
    static func windows(_ text: String, _ encoding: String.Encoding, typed: Bool) -> Data? {
        let tones: Set<Unicode.Scalar> = ["\u{300}", "\u{301}", "\u{303}", "\u{309}", "\u{323}"]
        var data = Data()
        for character in text {
            if !typed, let whole = String(character).precomposedStringWithCanonicalMapping.data(using: encoding), whole.count == 1 { data += whole; continue }
            let parts = String(character).decomposedStringWithCanonicalMapping.unicodeScalars
            let base = String(String.UnicodeScalarView(parts.filter { !tones.contains($0) })).precomposedStringWithCanonicalMapping
            guard let bytes = (base + String(String.UnicodeScalarView(parts.filter { tones.contains($0) }))).data(using: encoding) else { return nil }
            data += bytes
        }
        return data
    }
}
