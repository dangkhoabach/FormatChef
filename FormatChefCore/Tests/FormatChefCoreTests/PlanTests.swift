import Foundation
import Testing
@testable import FormatChefCore

struct PlanTests {
    let source = URL(fileURLWithPath: "/films/Phim gia đình.mkv")

    func plan(_ id: String, _ info: MediaInfo, _ options: FileOptions = FileOptions(), chip: EncoderChip = .appleSilicon, change: (inout ConversionSettings) -> Void = { _ in }) throws -> CommandPlan {
        var settings = try #require(Preset.builtIn(id)).settings
        change(&settings)
        return try CommandPlanner.plan(source: source, info: info, settings: settings, options: options, chip: chip)
    }

    @Test func aFileThatAlreadyPlaysEverywhereIsOnlyMovedToMP4() throws {
        let plan = try plan("plays-everywhere", .film())
        #expect(plan.copiesVideo && !plan.encodesVideo)
        #expect(plan.value("-c:v") == "copy" && plan.value("-c:a:0") == "copy")
        #expect(plan.value("-f") == "mp4" && plan.value("-movflags") == "+faststart")
    }

    @Test(arguments: [
        MediaInfo.film("hevc"), .film("h264", bitDepth: 10), .film("vp9"),
        .film("hevc", bitDepth: 10, transfer: "arib-std-b67"),
    ])
    func anythingElseIsEncodedInEightBits(info: MediaInfo) throws {
        let plan = try plan("plays-everywhere", info)
        #expect(plan.encodesVideo && plan.value("-c:v") == "h264_videotoolbox")
        #expect(try #require(plan.value("-vf")).hasSuffix("format=yuv420p"))
        #expect(plan.value("-q:v") == "66" && plan.value("-g") == "240")
    }

    @Test func intelGetsABitRateInPlaceOfAQuality() throws {
        for id in ["plays-everywhere", "smaller"] {
            let plan = try plan(id, .film("vp9"), chip: .intel)
            #expect(plan.value("-q:v") == nil)
            #expect(try #require(plan.value("-b:v")).hasSuffix("k"))
        }
        let small = EncoderTable.bitRate(.standard, codec: .h264, size: PixelSize(640, 360), frameRate: 30)
        let large = EncoderTable.bitRate(.standard, codec: .h264, size: PixelSize(3840, 2160), frameRate: 60)
        #expect(small < 1500 && large > 20_000)
    }

    @Test func hevcCarriesTheNameQuickTimeLooksForOnlyWhereItMatters() throws {
        #expect(try plan("smaller", .film()).value("-tag:v") == "hvc1")
        #expect(try plan("container-only", .film("hevc")).value("-tag:v") == "hvc1")
        #expect(try plan("smaller", .film()) { $0.setFormat(.mkv) }.value("-tag:v") == nil)
    }

    @Test func hdrStaysWhereTheCodecHoldsItAndIsConvertedWhereItDoesNot() throws {
        let hdr = MediaInfo.film("hevc", bitDepth: 10, transfer: "arib-std-b67")
        let kept = try plan("smaller", hdr)
        #expect(kept.value("-vf") == "format=p010le" && kept.value("-profile:v") == "main10")
        #expect(!kept.arguments.contains("-init_hw_device"))
        let converted = try plan("plays-everywhere", hdr)
        #expect(try #require(converted.value("-vf")).contains("scale_vt=color_matrix=bt709"))
        #expect(converted.arguments.contains("-init_hw_device"))
        #expect(try #require(plan("gif", hdr).value("-filter_complex")).contains("scale_vt"))
    }

    @Test func aFileWithoutSoundGetsNone() throws {
        let plan = try plan("plays-everywhere", .film(audio: []))
        #expect(!plan.arguments.contains { $0.hasPrefix("-c:a") })
        #expect(throws: ConversionFailure.noAudio) { try self.plan("mp3", .film(audio: [])) }
    }

    @Test func aFileOfSoundOnlyHasNoPictureToConvert() throws {
        let song = MediaInfo(kind: .audio, duration: 200, coverIndex: 1, audio: [AudioStream(index: 0, codec: "flac", sampleRate: 96_000, bitDepth: 24)])
        #expect(throws: ConversionFailure.noVideo) { try self.plan("plays-everywhere", song) }
        let mp3 = try plan("mp3", song)
        #expect(mp3.values("-map") == ["0:0", "0:1"] && mp3.value("-disposition:v:0") == "attached_pic")
        #expect(mp3.value("-ar:a") == "48000" && mp3.value("-b:a") == "192k")
        #expect(try plan("wav", song).value("-c:a") == "pcm_s24le")
        // Sound decoded from a lossy file has no more than 16 bits worth keeping.
        #expect(try plan("flac", .film()).value("-sample_fmt") == "s16")
        #expect(try plan("flac", song).value("-sample_fmt") == nil)
    }

    @Test func surroundIsKeptOrMixedDown() throws {
        let film = MediaInfo.film("vp9", audio: [AudioStream(codec: "ac3", channels: 6, bitRate: 448_000)])
        let kept = try plan("plays-everywhere", film)
        #expect(kept.value("-b:a:0") == "384k" && kept.value("-ac:a:0") == nil)
        let older = try plan("older-devices", film)
        #expect(older.value("-ac:a:0") == "2" && older.value("-b:a:0") == "160k")
        #expect(try plan("mp3", film).value("-ac:a") == "2")
        // The Mac's AAC and Apple Lossless have no 7.1 with speakers at the sides: what ffmpeg picks in its place has no subwoofer.
        let wide = MediaInfo.film(audio: [AudioStream(codec: "truehd", channels: 8, layout: "7.1")]), sound = MediaInfo(kind: .audio, audio: [AudioStream(index: 0, codec: "flac", channels: 8, layout: "7.1")])
        #expect(try plan("plays-everywhere", wide).value("-ch_layout:a:0") == "5.1(side)" && plan("m4a", sound).value("-ch_layout:a") == "5.1(side)" && plan("alac", sound).value("-ch_layout:a") == "5.1")
        #expect(try plan("flac", sound).value("-ch_layout:a") == nil && plan("opus", sound).value("-ch_layout:a") == nil && plan("m4a", sound) { $0.audio.channels = 2 }.value("-ch_layout:a") == nil)
        // One it has a place for stays as it is, and so does one of a list saved before layouts were read.
        for layout in ["5.1", "5.1(side)", "6.1", "7.1(wide)", "stereo", nil] {
            #expect(try plan("m4a", MediaInfo(kind: .audio, audio: [AudioStream(index: 0, codec: "flac", channels: 6, layout: layout)])).value("-ch_layout:a") == nil)
        }
        #expect(try plan("m4a", MediaInfo(kind: .audio, audio: [AudioStream(index: 0, codec: "flac", channels: 8)])).value("-ch_layout:a") == "5.1(side)")
    }

    @Test func theLimitsOfOlderDevicesAreSizeAndFrameRate() throws {
        let plan = try plan("older-devices", .film("hevc", PixelSize(3840, 2160), frameRate: 59.94))
        #expect(plan.value("-vf") == "fps=30,scale=1920:1080:flags=lanczos,setsar=1,format=yuv420p")
        #expect(plan.outputSize == PixelSize(1920, 1080))
        // Within the limits nothing is touched.
        #expect(try self.plan("older-devices", .film("hevc", PixelSize(1280, 720))).value("-vf") == "format=yuv420p")
    }

    @Test func sizesAreEvenNeverEnlargedAndCountTheShortSide() {
        #expect(CommandPlanner.outputSize(of: PixelSize(1081, 1921), maxShortSide: nil) == PixelSize(1080, 1920))
        #expect(CommandPlanner.outputSize(of: PixelSize(2160, 3840), maxShortSide: 1080) == PixelSize(1080, 1920))
        #expect(CommandPlanner.outputSize(of: PixelSize(640, 360), maxShortSide: 1080) == PixelSize(640, 360))
        #expect(CommandPlanner.outputSize(of: PixelSize(1920, 800), maxShortSide: 540) == PixelSize(1296, 540))
        #expect(CommandPlanner.outputSize(of: PixelSize(1920, 1080), maxShortSide: nil, rotation: 90) == PixelSize(1080, 1920))
    }

    @Test func turningIsDoneByEncoding() throws {
        let plan = try plan("plays-everywhere", .film()) { $0.video.rotation = 90 }
        #expect(plan.encodesVideo && plan.outputSize == PixelSize(1080, 1920))
        #expect(plan.value("-vf") == "transpose=clock,format=yuv420p")
    }

    @Test func aContainerThatCannotHoldTheCodecSaysSo() {
        #expect(throws: ConversionFailure.containerCannotHold(codec: "vp9", format: .mov)) {
            try self.plan("container-only", .film("vp9")) { $0.setFormat(.mov) }
        }
    }

    @Test func changingOnlyTheContainerStillMakesTheSoundPlayable() throws {
        let plan = try plan("container-only", .film(audio: [AudioStream(codec: "vorbis"), AudioStream(index: 3, codec: "aac")]))
        #expect(plan.value("-c:v") == "copy" && plan.value("-c:a:0") == "aac_at" && plan.value("-c:a:1") == "copy")
    }

    @Test func aFastCutCopiesAndAnExactOneEncodes() throws {
        let fast = try plan("smaller", .film(), FileOptions(cut: TimeRangeCut(start: 4, end: 9, mode: .fast)))
        #expect(fast.copiesVideo && fast.value("-ss") == "4.000000" && fast.value("-t") == "5.000000" && fast.duration == 5)
        let exact = try plan("plays-everywhere", .film(), FileOptions(cut: TimeRangeCut(start: 4, end: 9, mode: .exact)))
        #expect(exact.encodesVideo && exact.value("-c:a:0") == "aac_at")
        #expect(try #require(exact.arguments.firstIndex(of: "-ss")) < #require(exact.arguments.firstIndex(of: "-i")))
    }

    @Test func theSoundCanBeChosenDroppedOrReplaced() throws {
        let film = MediaInfo.film(audio: [AudioStream(index: 1, codec: "aac"), AudioStream(index: 2, codec: "aac")])
        #expect(try plan("plays-everywhere", film).values("-map") == ["0:0", "0:1", "0:2"])
        #expect(try plan("plays-everywhere", film, FileOptions(audio: .track(2))).values("-map") == ["0:0", "0:2"])
        #expect(try plan("plays-everywhere", film, FileOptions(audio: .none)).values("-map") == ["0:0"])
        let replaced = try plan("plays-everywhere", film, FileOptions(audio: .replace(URL(fileURLWithPath: "/music/-song.mp3"))))
        #expect(replaced.values("-map") == ["0:0", "1:a:0"] && replaced.values("-i") == [source.path, "/music/-song.mp3"])
        // Not longer than the picture.
        #expect(replaced.values("-t") == ["60.000000"])
    }

    @Test func subtitlesTakeTheFormOfTheContainer() throws {
        let film = MediaInfo.film(subtitles: [SubtitleStream(index: 2, codec: "subrip"), SubtitleStream(index: 3, codec: "hdmv_pgs_subtitle")])
        #expect(try plan("plays-everywhere", film).values("-c:s:0") == ["mov_text"])
        #expect(try plan("plays-everywhere", film).values("-c:s:1") == [])
        let mkv = try plan("smaller", film, FileOptions(subtitles: SubtitleChoice(file: URL(fileURLWithPath: "/s/vi.ass"), language: "vie"))) { $0.setFormat(.mkv) }
        #expect(mkv.values("-c:s:0") == ["copy"] && mkv.values("-c:s:1") == ["copy"] && mkv.values("-c:s:2") == ["copy"])
        #expect(mkv.value("-metadata:s:s:2") == "language=vie" && mkv.values("-map").last == "1:0")
    }

    @Test func subtitleFileFollowTheCutAndCannotLeaveTheFilter() throws {
        let style = SubtitleStyle(fontName: "Arial':x=[1]", fontSize: 22, position: .top)
        let choice = SubtitleChoice(file: URL(fileURLWithPath: "/s/it's, here.srt"), mode: .burned(style))
        let plan = try plan("plays-everywhere", .film(), FileOptions(cut: TimeRangeCut(start: 5, end: 8), subtitles: choice))
        #expect(plan.encodesVideo && plan.subtitleFile == choice.file)
        #expect(plan.value("-vf") == "setpts=PTS+5.000000/TB,subtitles=filename=subtitles.srt:force_style='FontName=Arialx1,FontSize=22,Alignment=8',setpts=PTS-5.000000/TB,format=yuv420p")
    }

    @Test func everyPresetReadsFilesOnlyAndNamesItsContainer() throws {
        let film = MediaInfo.film("vp9", subtitles: [SubtitleStream(index: 2, codec: "subrip")])
        for preset in Preset.builtIn where preset.settings.format.family != .image {
            let plan = try CommandPlanner.plan(source: source, info: preset.id == "container-only" ? .film() : film, settings: preset.settings, chip: .appleSilicon)
            #expect(plan.value("-protocol_whitelist") == "file,pipe,fd", "\(preset.id)")
            #expect(plan.arguments.suffix(2).first == "-f", "\(preset.id)")
            #expect(plan.arguments.contains(source.path), "\(preset.id)")
        }
    }

    @Test func aContainerNeverKeepsACodecItCannotHold() {
        for format in OutputFormat.formats(.video) {
            for codec in VideoCodec.allCases {
                let settings = ConversionSettings(format: format, video: VideoSettings(codec: codec))
                #expect(format.videoCodecs.contains(settings.video.codec))
            }
        }
    }

    @Test func onlyHDThatDoesNotSayItsColoursIsGivenThem() {
        func isLabelled(_ size: PixelSize, _ colorSpace: String?, transfer: String? = nil, pixelFormat: String = "yuv420p") -> Bool {
            !CommandPlanner.colors(of: VideoStream(codec: "h264", size: size, pixelFormat: pixelFormat, colorTransfer: transfer, colorSpace: colorSpace)).isEmpty
        }
        for size in [PixelSize(1920, 1080), PixelSize(1280, 534), PixelSize(960, 720), PixelSize(720, 1280)] { #expect(isLabelled(size, "unknown"), "\(size)") }
        for size in [PixelSize(640, 360), PixelSize(1024, 576), PixelSize(480, 720)] { #expect(!isLabelled(size, "unknown"), "\(size)") }
        let hd = PixelSize(1920, 1080)
        #expect(!isLabelled(hd, "smpte170m") && !isLabelled(hd, nil))
        #expect(!isLabelled(hd, "unknown", transfer: "arib-std-b67") && !isLabelled(hd, "unknown", pixelFormat: "bgra"))
    }
}
