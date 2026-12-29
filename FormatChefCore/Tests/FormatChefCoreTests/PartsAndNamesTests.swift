import CoreGraphics
import Foundation
import Testing
@testable import FormatChefCore

/// How new files are named.
struct NameTemplateTests {
    let values: [NameTemplate.Place: String] = [.name: "Beach", .preset: "Under 10 MB", .size: "1920x1080", .codec: "H264", .number: "03", .date: "2026-01-02"]

    @Test(arguments: [
        ("{name}", "Beach"), ("{date} {name} ({size})", "2026-01-02 Beach (1920x1080)"), ("Holiday {number}", "Holiday 03"),
        ("{name} - {preset}", "Beach - Under 10 MB"), ("{name}/{codec}: a", "Beach-H264- a"), ("{name} {what} {", "Beach {what} {"), ("...{name}\n", "Beach"),
    ])
    func placesAreFilledIn(text: String, name: String) {
        #expect(NameTemplate(text).baseName(values) == name)
    }

    @Test func whatIsMissingLeavesNothingBehind() {
        let sound: [NameTemplate.Place: String] = [.name: "Song"]
        #expect(NameTemplate("{name} - {size}").baseName(sound) == "Song")
        #expect(NameTemplate("{size} · {name} ({codec}) 2").baseName(sound) == "Song 2")
        #expect(NameTemplate("{name} - {size} - x").baseName(sound) == "Song - x")
        #expect(NameTemplate("{size}").baseName(sound) == "Song" && NameTemplate(" ").baseName(sound) == "Song" && NameTemplate("").baseName([:]) == "FormatChef")
    }

    @Test func theOriginalsNameStaysAsItIsAndNeverGetsTooLong() {
        #expect(NameTemplate.standard.baseName([.name: " .a  b -"]) == " .a  b -")
        let long = String(repeating: "ế", count: 85)
        #expect(NameTemplate("{name}{name}").baseName([.name: long]).utf8.count <= 240 && NameTemplate("{name}{name}").baseName([.name: long]).hasPrefix("ếế"))
    }

    @Test func theNameTellsWhatIsWritten() throws {
        let folder = try Folder()
        let source = folder.file("Film.mkv")
        try Data().write(to: source)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: source.path)
        let request = { (id: String, info: MediaInfo, options: FileOptions) in
            ConversionRequest(source: source, info: info, settings: Preset.builtIn(id)!.settings, options: options,
                              naming: .init(template: NameTemplate("{number} {name} {codec} {format} {size} {created} {preset}"), preset: "TV", number: 7))
        }
        #expect(request("smallest", .film(), FileOptions()).baseName(size: PixelSize(1280, 720)) == "07 Film AV1 MP4 1280x720 2023-11-15 TV" || TimeZone.current.secondsFromGMT() < 6400)
        // Kept as it is: the codec it has.
        #expect(request("container-only", .film("hevc"), FileOptions()).baseName(size: nil).hasPrefix("07 Film HEVC MP4 2023"))
        var part = FileOptions(cut: TimeRangeCut(start: 0, end: 1))
        part.partNumber = 2
        #expect(request("mp3", .film(), part).baseName(size: nil).hasPrefix("07 Film-02 MP3 MP3 2023"))
        #expect(ConversionRequest(source: source, info: .film(), settings: Preset.builtIn("mp3")!.settings, options: part).baseName(size: nil) == "Film-02")
        let now = try #require(DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 3, day: 4, hour: 15, minute: 6).date)
        #expect(ConversionRequest(source: source, info: .film(), settings: Preset.builtIn("mp3")!.settings, naming: .init(template: NameTemplate("{date} {time}"))).baseName(size: nil, at: now) == "2026-03-04 15.06")
    }
}

/// Arguments of one's own.
struct ExtraArgumentsTests {
    @Test func theTextIsSplitAsAShellWould() throws {
        #expect(try ExtraArguments.words(#"-metadata title="My  film" -vf 'eq=gamma=1.2' a\ b "x\"y" ''"#) == ["-metadata", "title=My  film", "-vf", "eq=gamma=1.2", "a b", "x\"y", ""])
        #expect(try ExtraArguments.words("  \n ") == [])
        #expect(throws: ExtraArguments.Problem.openQuote) { try ExtraArguments("-metadata title='x") }
    }

    @Test func optionsAndFiltersGoWhereTheyBelong() throws {
        let extra = try ExtraArguments("-tune hq -vf hue=s=0,unsharp -b:v 5M -filter:a:0 'volume=2' -metadata title=x -an")
        #expect(extra.options == ["-tune", "hq", "-b:v", "5M", "-metadata", "title=x", "-an"])
        #expect(extra.videoFilters == ["hue=s=0,unsharp"] && extra.audioFilters == ["volume=2"] && extra.needsEncoding)
        #expect(try ExtraArguments("-metadata title=x -movflags +frag_keyframe").needsEncoding == false)
        #expect(try ExtraArguments(nil) == ExtraArguments())
        // Values of an option may look like options or files; they are only ever values.
        #expect(try ExtraArguments("-metadata -y").options == ["-metadata", "-y"])
    }

    /// Whatever could name another file, or change what FormatChef decides.
    @Test(arguments: [
        "out.mp4", "-an out.mp4", "-b:v 5M /tmp/x", "--help", "-", "-/vf x", "- i", "-i x", "-y", "-noan", "-nostdin", "-noautorotate out.mp4", "-xerror out.mp4", "-map 0:1",
        "-filter_complex movie=x", "-lavfi x", "-filter_script:v x", "-attach x", "-dump_attachment:t x", "-passlogfile x", "-vstats_file x", "-report", "-progress x",
        "-sdp_file x", "-fpre x", "-vpre x", "-stats_enc_post x", "-print_graphs_file x", "-f tee", "-protocol_whitelist http", "-init_hw_device x", "-t 5", "-ss 5", "-filter x=1", "-vn",
        "-b:v",
        "-vf movie=/etc/passwd", "-vf subtitles=x", "-vf hue=s=0,movie=x", "-vf [in]movie=x[out]", "-vf 'hue=s=0;amovie=x'", "-vf metadata=print:file=x", "-af ametadata=mode=print:file=x",
        "-vf lut3d=x", "-vf drawtext=textfile=x", "-vf curves=psfile=x", "-vf 'null[a];[a]  movie=x'", "-vf 'm\\ovie=x'", "-vf \"hue=h='1,movie=y',movie=x\"", "-vf movie@a=x",
        "-vf coreimage=filter=x", "-vf sws_flags=lanczos;movie=x", "-af arnndn=m=x", "-af loudnorm=stats_file=x", "-vf ", "-vf ''", "-vf hue,", "-vf hue]x",
    ])
    func whatCouldTouchOtherFilesIsRefused(text: String) {
        #expect(throws: ExtraArguments.Problem.self) { try ExtraArguments(text) }
    }

    /// ffmpeg reads the value of an option written as "/h" from the file of that name.
    @Test(arguments: ["hue=/h=/tmp/h.txt", "hue=s=0:/h=h.txt", "hue= /h=h.txt", "null,hue=s=0: \t/h=h.txt", "'hue=/h=h.txt'", "hue='/h=h.txt'", #"hue=\/h=h.txt"#, #"hue=s=0\:/h=h.txt"#, "[0:v]null[a];[a]hue@x=/h=h.txt"])
    func noFilterReadsAnOptionFromAFile(_ graph: String) {
        #expect(throws: ExtraArguments.Problem.self) { try ExtraArguments("-vf \"\(graph.replacingOccurrences(of: "\\", with: "\\\\"))\"") }
    }

    @Test func aFractionIsNoFile() throws {
        #expect(try ExtraArguments("-vf crop=iw/2:ih/2,setsar=1/1,fps=30000/1001").videoFilters.count == 1)
    }

    @Test func commasInQuotesAndLabelsAreRead() throws {
        for graph in ["fade=enable='between(t,0,5)'", #"geq=lum=between(X\,0\,5)"#, "split[a][b];[a]hflip[c];[b][c]hstack", "scale@big=640:-2,format=gray"] {
            #expect(try ExtraArguments("-vf \"\(graph.replacingOccurrences(of: "\\", with: "\\\\"))\"").videoFilters == [graph])
        }
    }

    @Test func theyJoinTheCommand() throws {
        let source = URL(fileURLWithPath: "/films/a.mkv")
        let plan = { (id: String, text: String, info: MediaInfo) in
            var settings = Preset.builtIn(id)!.settings
            settings.ffmpegArguments = text
            return try CommandPlanner.plan(source: source, info: info, settings: settings, chip: .appleSilicon)
        }
        let film = MediaInfo.film(audio: [AudioStream(codec: "aac", bitRate: 128_000)])
        // A film that fits is still only repacked, unless something asks for encoding.
        let named = try plan("plays-everywhere", "-metadata title='A film'", film)
        #expect(named.copiesVideo && named.value("-metadata") == "title=A film" && named.value("-c:a:0") == "copy")
        let gray = try plan("plays-everywhere", "-vf hue=s=0 -af volume=2 -g 30", film)
        #expect(gray.encodesVideo && gray.value("-vf") == "hue=s=0,format=yuv420p" && gray.value("-filter:a:0") == "volume=2" && gray.values("-g") == ["240", "30"])
        #expect(gray.arguments.suffix(5) == ["-nostats", "-progress", "pipe:1", "-f", "mp4"])
        #expect(try #require(plan("gif", "-vf hue=s=0", film).value("-filter_complex")).contains("lanczos,setsar=1,hue=s=0,split[a][b]"))
        #expect(try plan("mp3", "-af volume=2", film).value("-filter:a") == "volume=2")
        #expect(throws: ConversionFailure.arguments(.optionNotAllowed("-i"))) { try plan("mp3", "-i x", film) }
    }

    /// ffmpeg itself is asked: each filter is there, and has no option for a file.
    @Test(.enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
    func theFiltersAllowedTakeNoFiles() async throws {
        try await withThrowingTaskGroup(of: String?.self) { group in
            for name in ExtraArguments.filters {
                group.addTask {
                    let lines = Lines()
                    _ = try await ToolProcess(tools.ffmpeg, arguments: ["-hide_banner", "-h", "filter=\(name)"]) { lines.append($0) }.run()
                    if !lines.all.contains(where: { $0.hasPrefix("Filter \(name)") }) { return "\(name) isn't there" }
                    let file = lines.all.first { $0.contains("<string>") && $0.range(of: "file|path|model|url|plugin|script|destination", options: [.regularExpression, .caseInsensitive]) != nil }
                    return file.map { "\(name): \($0)" }
                }
            }
            var problems: [String] = []
            for try await problem in group { if let problem { problems.append(problem) } }
            #expect(problems.sorted() == [])
        }
    }

    /// Every option ffmpeg calls its own is either in the list of what is refused or known to be harmless here.
    @Test(.enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
    func ffmpegHasNoOptionNobodyLookedAt() async throws {
        let lines = Lines()
        _ = try await ToolProcess(tools.ffmpeg, arguments: ["-hide_banner", "-h", "long"]) { lines.append($0) }.run()
        let names = lines.all.compactMap { $0.wholeMatch(of: /-([a-z][A-Za-z0-9_]*)(\[?:?<?.*)? +.*/).map { String($0.1) } }
        #expect(names.count > 100)
        let known = Set("""
            c codec metadata disposition q qscale profile filter bsf tag b ab r fpsmax s aspect stereo3d pix_fmt rc_override vcodec acodec scodec timecode vf af intra_matrix inter_matrix \
            chroma_intra_matrix vtag atag stag fps_mode force_fps force_key_frames aq ar ac an apad sample_fmt channel_layout ch_layout sn dn time_base enc_time_base bitexact shortest \
            copyinkf bits_per_raw_sample map_metadata map_chapters muxdelay muxpreload max_muxing_queue_size
            """.split(whereSeparator: \.isWhitespace).map(String.init))
        let passed = Set(names).filter { name in !known.contains(name) && (try? ExtraArguments("-\(name) x")) != nil }
        #expect(passed.sorted() == [])
    }
}

/// Several parts of one file: what the commands say.
struct PartsPlanTests {
    let source = URL(fileURLWithPath: "/films/a.mkv")
    let parts = [TimeRangeCut(start: 5, end: 10), TimeRangeCut(start: 20, end: 40)]

    func request(_ info: MediaInfo, _ options: FileOptions, _ id: String = "plays-everywhere", rotation: Int = 0) throws -> CommandPlan {
        var settings = Preset.builtIn(id)!.settings
        settings.video.rotation = rotation
        let request = ConversionRequest(source: source, info: info, settings: settings, options: options)
        return try CommandPlanner.plan(source: source, info: request.info, settings: settings, options: request.options, chip: .appleSilicon)
    }

    @Test func partsAreReadOneByOneAndPutTogether() throws {
        var options = FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 1))
        options.parts = parts
        let plan = try request(.film(), options)
        #expect(plan.encodesVideo && plan.duration == 25 && plan.outputSize == PixelSize(960, 1080))
        #expect(plan.values("-ss") == ["5.000000", "20.000000"] && plan.values("-t") == ["5.000000", "20.000000"] && plan.values("-i") == [source.path, source.path])
        #expect(options.keptDuration == 25 && ConversionRequest(source: source, info: .film(), settings: Preset.builtIn("mp3")!.settings, options: options).baseName(size: nil) == "a")
        #expect(CommandPlanner.keepsVideo(.film(), settings: Preset.builtIn("container-only")!.settings, options: options) == false)
    }

    @Test func theChosenSoundIsTheOneInThem() throws {
        let film = MediaInfo.film(audio: [AudioStream(index: 1, codec: "aac"), AudioStream(index: 2, codec: "ac3", channels: 6)])
        var options = FileOptions(audio: .track(2))
        options.parts = parts
        let graph = try #require(request(film, options).value("-filter_complex"))
        #expect(graph.contains("[0:2]aformat=sample_rates=48000:channel_layouts=5.1[a0]") && !graph.contains("[0:1]"))
        #expect(try request(film, FileOptions(parts: parts, audio: .none)).value("-filter_complex")?.contains("a=0[picture]") == true)
    }

    @Test func subtitlesAreDrawnOnEachPartAtItsOwnTime() throws {
        let file = URL(fileURLWithPath: "/films/a.srt")
        var options = FileOptions(parts: parts, subtitles: SubtitleChoice(file: file, mode: .burned(SubtitleStyle())))
        let plan = try request(.film(), options, rotation: 90)
        let graph = try #require(plan.value("-filter_complex"))
        #expect(plan.burnedSubtitles == file)
        #expect(graph.components(separatedBy: "transpose=clock,setpts=PTS+").count == 3 && graph.components(separatedBy: "transpose").count == 3 && graph.components(separatedBy: "subtitles=").count == 3)
        #expect(graph.contains("setpts=PTS+5.000000/TB") && graph.contains("setpts=PTS-20.000000/TB"))
        // A track would have the times of the whole film.
        options.subtitles?.mode = .track
        #expect(try request(.film(), options).values("-i") == [source.path, source.path])
    }
}

/// The same with real files.
@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
@MainActor
struct PartsTests {
    let folder: Folder
    init() throws { folder = try Folder() }

    func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < end)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Red for two seconds, then green, then blue, with a tone.
    func film() async throws -> URL {
        let file = folder.file("Film.mp4")
        let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y"] + ["red", "green", "blue"].flatMap { ["-f", "lavfi", "-i", "color=\($0):s=320x180:r=30:d=2"] }
            + ["-f", "lavfi", "-i", "sine=440:d=6", "-filter_complex", "[0][1][2]concat=n=3[v]", "-map", "[v]", "-map", "3", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-g", "30", "-pix_fmt", "yuv420p", "-c:a", "aac_at", file.path]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
        return file
    }

    func color(_ file: URL, at time: Double) async throws -> String {
        let info = try await tools.inspect(file)
        let image = try #require(await tools.frames(of: file, info: info, at: [time], height: 20).first).image
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return ["red", "green", "blue"][pixel.prefix(3).enumerated().max { $0.element < $1.element }!.offset]
    }

    func result(_ job: ConversionJob) throws -> ConversionResult {
        guard case .done(let result) = job.state else { throw ConversionFailure.encoder(message: "\(job.state)") }
        return result
    }

    @Test func theMiddleIsLeftOut() async throws {
        let queue = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists)
        let job = queue.add([try await film()], preset: Preset.builtIn("container-only"))[0]
        try await until { job.state == .ready }
        queue.assemble(job.id, from: [TimeRangeCut(start: 0.5, end: 1.5), TimeRangeCut(start: 4.5, end: 6)])
        // As it is, nothing can be put together.
        #expect(job.presetID == "plays-everywhere" && job.canStart && !job.isJoined && queue.unfinished[0].options.parts?.count == 2)
        queue.start()
        try await until { job.hasEnded && job.state != .ready }
        let file = try result(job).file
        #expect(file.lastPathComponent == "Film 2.mp4")
        let info = try await tools.inspect(file)
        #expect(abs((info.duration ?? 0) - 2.5) < 0.1 && info.audio.count == 1)
        #expect(try await color(file, at: 0.8) == "red")
        #expect(try await color(file, at: 1.2) == "blue")
    }

    @Test(arguments: [TimeRangeCut.Mode.fast, .exact])
    func oneFileForEachPart(mode: TimeRangeCut.Mode) async throws {
        let queue = ConversionQueue(tools: tools, temporaryFiles: folder.temporaryFiles, lists: folder.lists)
        queue.nameTemplate = NameTemplate("{name} {number}")
        let job = queue.add([try await film()])[0]
        try await until { job.state == .ready }
        let parts = queue.divide(job.id, into: (0..<3).map { TimeRangeCut(start: Double($0) * 2, end: Double($0 + 1) * 2, mode: mode) })
        #expect(queue.jobs.map(\.id) == parts.map(\.id) && parts.map(\.options.partNumber) == [1, 2, 3] && parts.allSatisfy(\.canStart))
        // The whole file may be added beside its parts.
        #expect(queue.add([job.source]).count == 1)
        queue.start(Set(parts.map(\.id)))
        try await until { parts.allSatisfy { $0.hasEnded && $0.state != .ready } }
        for (part, expected) in zip(parts, [("Film-01 01.mp4", "red"), ("Film-02 02.mp4", "green"), ("Film-03 03.mp4", "blue")]) {
            let file = try result(part).file
            #expect(file.lastPathComponent == expected.0)
            #expect(try await color(file, at: 1) == expected.1)
            let length = try await tools.inspect(file).duration
            #expect(abs((length ?? 0) - 2) < 0.15)
        }
    }

    @Test func manyPartsOfASound() async throws {
        let tone = folder.file("a.wav")
        try await makeTone(tone, seconds: 20)
        var options = FileOptions()
        options.parts = (0..<20).map { TimeRangeCut(start: Double($0), end: Double($0) + 0.5) }
        let info = try await tools.inspect(tone)
        let result = try await Converter(ConversionRequest(source: tone, info: info, settings: Preset.builtIn("flac")!.settings, options: options), tools: tools, temporaryFiles: folder.temporaryFiles).run()
        let length = try await tools.inspect(result.file).duration
        #expect(result.file.lastPathComponent == "a.flac" && abs((length ?? 0) - 10) < 0.05)
    }

    @Test func argumentsOfOnesOwnReachTheFile() async throws {
        let film = try await film()
        var settings = Preset.builtIn("plays-everywhere")!.settings
        settings.ffmpegArguments = "-metadata title='Ngày hè' -vf \"hue=s=0,scale=160:-2\" -af volume=0.5"
        let info = try await tools.inspect(film)
        let converter = Converter(ConversionRequest(source: film, info: info, settings: settings, naming: .init(template: NameTemplate("{size}"))), tools: tools, temporaryFiles: folder.temporaryFiles)
        let result = try await converter.run()
        #expect(result.size == PixelSize(160, 90) && result.file.lastPathComponent == "160x90.mp4" && result.breaksOffAt == nil)
        let lines = Lines()
        _ = try await ToolProcess(tools.ffprobe, arguments: ["-v", "error", "-show_entries", "format_tags=title", "-of", "csv=p=0", result.file.path]) { lines.append($0) }.run()
        #expect(lines.all == ["Ngày hè"])
        #expect(converter.currentLog.commands.last?.contains("'title=Ngày hè'") == true)
    }
}
