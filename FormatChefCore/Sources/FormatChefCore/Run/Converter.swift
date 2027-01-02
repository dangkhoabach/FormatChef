import Foundation
import ImageIO

/// One file to convert, with everything decided.
public struct ConversionRequest: Sendable {
    public var source: URL
    public var info: MediaInfo
    public var settings: ConversionSettings
    public var options: FileOptions
    /// Where the new file goes; nil puts it beside the original.
    public var folder: URL?
    /// How the new file is named, with what the file itself doesn't tell.
    public var naming: Naming
    /// The files a film is made of, in their order, when `options` has a sequence. Asked for when they are needed: ten thousand take a moment to find out.
    public var pictures: @Sendable () -> [URL]
    /// Somebody has seen how many pictures will be taken out of the film, and agreed.
    public var isConfirmed: Bool
    /// The new file gets the days the original was made and changed.
    public var keepsDates = false

    public struct Naming: Hashable, Sendable {
        public var template: NameTemplate
        public var preset: String
        public var number: Int

        public init(template: NameTemplate = .standard, preset: String = "", number: Int = 1) {
            self.template = template
            self.preset = preset
            self.number = number
        }
    }

    public init(source: URL, info: MediaInfo, settings: ConversionSettings, options: FileOptions = FileOptions(), folder: URL? = nil, naming: Naming = Naming(), pictures: @autoclosure @escaping @Sendable () -> [URL] = [], isConfirmed: Bool = false) {
        self.source = source
        // Frames are taken out of the parts where they are: putting the parts together would encode them for nothing.
        (self.options, self.info) = settings.takesFrames ? (options, info) : options.assembled(source, info)
        self.settings = settings
        self.folder = folder
        self.naming = naming
        self.pictures = pictures
        self.isConfirmed = isConfirmed
    }

    public var destination: URL { folder ?? source.deletingLastPathComponent() }
    /// "Beach", "Beach + 2" for three files made into one, "Beach-02" for the second of the files one was divided into.
    public static func name(of source: URL, options: FileOptions) -> String {
        if let sequence = options.sequence { return sequence.pictures.name }
        let name = source.deletingPathExtension().lastPathComponent
        if let number = options.partNumber { return name + String(format: "-%02d", number) }
        // Several parts of one file are still that file.
        return options.joined.contains { $0.source != source } ? name + " + \(options.joined.count - 1)" : name
    }

    /// The name of the new file, without its extension, once its picture's size is known.
    func baseName(size: PixelSize?, at now: Date = Date()) -> String {
        guard naming.template != .standard else { return naming.template.baseName([.name: Self.name(of: source, options: options)]) }
        let day = { (date: Date) in date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))) }
        let time = now.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let created = (try? source.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        return naming.template.baseName([
            .name: Self.name(of: source, options: options), .created: created.map(day) ?? "", .date: day(now), .time: time, .preset: naming.preset,
            .format: settings.format.name, .codec: codecName, .size: size.map { "\($0.width)x\($0.height)" } ?? "", .number: String(format: "%02d", naming.number),
        ])
    }

    private var codecName: String {
        guard settings.format.family == .video else { return settings.format.name }
        let codec = CommandPlanner.keepsVideo(info, settings: settings, options: options) ? info.video?.codec ?? "" : CommandPlanner.ffmpegName(settings.video.codec)
        return codec == "prores" ? "ProRes" : codec.uppercased()
    }

    var sources: [URL] { options.joined.isEmpty ? [source] : options.joined.map(\.source) }
    /// Seconds of the original that go into the new file, before any change of speed.
    var sourceDuration: Double? { options.keptDuration ?? info.duration }
    var speed: Double { CommandPlanner.speed(info, settings: settings, options: options) }
    var duration: Double? { CommandPlanner.duration(info, settings: settings, options: options) }
}

public struct ConversionResult: Hashable, Sendable {
    /// The new file, or the folder with the pictures taken out of a film.
    public var file: URL
    public var bytes: Int64
    public var seconds: Double
    /// Of the picture written; nil for sound.
    public var size: PixelSize?
    /// How far the original could be read, in seconds, when it is damaged and breaks off before its end.
    public var breaksOffAt: Double?
    /// Part of the original picture is missing or was written over, and so it is in the new file.
    public var originalIsDamaged: Bool
    /// How many pictures are in the folder.
    public var pictureCount: Int?

    public init(file: URL, bytes: Int64, seconds: Double, size: PixelSize? = nil, breaksOffAt: Double? = nil, originalIsDamaged: Bool = false, pictureCount: Int? = nil) {
        self.file = file
        self.bytes = bytes
        self.seconds = seconds
        self.size = size
        self.breaksOffAt = breaksOffAt
        self.originalIsDamaged = originalIsDamaged
        self.pictureCount = pictureCount
    }
}

/// Converts one file: writes beside the final place under a temporary name, reads the result back, and only then names it.
/// The original is only ever read.
public final class Converter: @unchecked Sendable {
    /// What the job's log shows: the commands run and what ffmpeg wrote.
    public struct Log: Sendable {
        public var commands: [String] = []
        public var lines: [String] = []
    }

    private let request: ConversionRequest
    private let tools: MediaTools
    private let temporaryFiles: TemporaryFiles
    private let chip: EncoderChip
    private let onProgress: @Sendable (ConversionProgress) -> Void
    private let lock = NSLock()
    private var process: ToolProcess?
    private var feeder: FrameFeeder?
    private var isPaused = false
    private var log = Log()
    /// Measured once, before the first run that needs it.
    private var loudness: [SoundSource: Loudness] = [:]
    /// For the tests; see `ToolProcess.pause()`.
    var breathInterval = 20.0
    /// Whether the encoder in the app makes AVIF pictures. The tests say so on a Mac that writes them itself.
    var makesAVIF = !ImageConverter.macWritesAVIF
    /// What the encoder of AVIF pictures may use. The tests have one of their own.
    var memory = AVIF.memory

    public init(
        _ request: ConversionRequest, tools: MediaTools, temporaryFiles: TemporaryFiles, chip: EncoderChip = .current,
        onProgress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) {
        self.request = request
        self.tools = tools
        self.temporaryFiles = temporaryFiles
        self.chip = chip
        self.onProgress = onProgress
    }

    public var currentLog: Log { lock.withLock { log } }

    public func pause() {
        lock.withLock {
            isPaused = true
            // A film made of pictures only gets no more of them.
            if let feeder { feeder.pause() } else { process?.pause() }
        }
    }

    public func resume() {
        lock.withLock {
            isPaused = false
            if let feeder { feeder.resume() } else { process?.resume() }
        }
    }

    /// Runs to the end; cancelling the task stops ffmpeg and leaves nothing behind.
    public func run() async throws -> ConversionResult {
        let started = Date()
        let folder = request.destination
        guard sourcesAreThere else { throw ConversionFailure.sourceMissing }
        guard FileManager.default.isWritableFile(atPath: folder.path) else { throw ConversionFailure.cannotWrite(folder: folder.path) }

        let temporary = OutputPlacement.temporaryURL(in: folder)
        temporaryFiles.add(temporary)
        defer { temporaryFiles.remove(temporary) }

        do {
            return try await convert(in: folder, at: temporary, since: started)
        } catch let failure as ConversionFailure {
            guard case .encoder = failure else { throw failure }
            // ffmpeg doesn't always say so: what it was writing or reading went away, with a disk that was unplugged for one.
            if !sourcesAreThere { throw ConversionFailure.sourceMissing }
            // ffmpeg may also have given up before it made the file: then one can be made there.
            let canWrite = FileManager.default.fileExists(atPath: temporary.path) || FileManager.default.createFile(atPath: temporary.path, contents: nil)
            if !FileManager.default.isWritableFile(atPath: folder.path) || !canWrite { throw ConversionFailure.cannotWrite(folder: folder.path) }
            throw hasNoRoom(in: folder) ? .diskFull : failure
        }
    }

    private var sourcesAreThere: Bool { request.sources.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } }

    private func convert(in folder: URL, at temporary: URL, since started: Date) async throws -> ConversionResult {
        if request.settings.takesFrames { return try await takeFrames(in: folder, by: temporary, since: started) }
        var size: PixelSize?, breaksOffAt: Double?, isDamaged = false
        if request.settings.format.family == .image {
            async let damaged = tools.isDamaged(request.source, format: request.info.formatName)
            size = try await convertPicture(to: temporary)
            isDamaged = await damaged
            // Written by a program, not by macOS itself, and useless when that can't show it.
            if request.settings.format == .jxl, ImageConverter.inspect(temporary)?.imageSize == nil { throw ConversionFailure.encoder(message: "") }
        } else {
            guard tools.arePresent else { throw ConversionFailure.toolMissing }
            if let still = request.options.still?.file, !FileManager.default.fileExists(atPath: still.path) { throw ConversionFailure.picture(name: still.lastPathComponent) }
            try await measure()
            if request.settings.format.family == .video, case .targetSize(let bytes) = request.settings.video.rate, !keepsVideo {
                size = try await fit(into: bytes, at: temporary)
            } else {
                let command = try plan(nil)
                if let shape = command.frames {
                    try await encode(command, of: shape, to: temporary)
                } else {
                    try await encode(command, to: temporary)
                }
                size = command.outputSize
            }
            // A file that can't be read back is no result, whatever ffmpeg's exit code says.
            var written = try? await tools.probe(temporary)
            // A film in which nothing moves is a WebP of one picture, which ffprobe takes for no film.
            if written == nil, request.settings.format.family == .animation { written = ImageConverter.inspect(temporary) }
            guard let written else {
                throw Task.isCancelled ? ConversionFailure.cancelled : .encoder(message: "")
            }
            if [.video, .audio].contains(request.settings.format.family) {
                // Nothing but a header: the original has a track and nothing in it.
                guard let duration = written.duration else { throw ConversionFailure.unreadable }
                breaksOffAt = breakingPoint(duration)
            }
            // One's own arguments may change the size.
            if request.settings.ffmpegArguments != nil, size != nil { size = written.video?.size ?? written.imageSize ?? size }
        }
        if Task.isCancelled { throw ConversionFailure.cancelled }
        let bytes = Self.fileSize(temporary)
        if request.keepsDates { Self.copyDates(from: request.source, to: temporary) }
        let file = try OutputPlacement.place(temporary, base: request.baseName(size: size), fileExtension: request.settings.format.fileExtension, folder: folder)
        return ConversionResult(file: file, bytes: bytes, seconds: Date().timeIntervalSince(started), size: size, breaksOffAt: breaksOffAt, originalIsDamaged: isDamaged)
    }

    /// ffmpeg converts what it can of a damaged file and calls that a success. Both have to be there: something it
    /// complained about, and a result clearly shorter than the original says it is.
    private func breakingPoint(_ written: Double) -> Double? {
        guard request.settings.ffmpegArguments == nil, request.options.sequence == nil, let expected = request.duration, written < expected * 0.98 - 1, !currentLog.lines.isEmpty else { return nil }
        return (request.options.cut?.start ?? 0) + written * request.speed
    }

    private func hasNoRoom(in folder: URL) -> Bool {
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        return free.map { $0 < 1_000_000 } ?? false
    }

    private var keepsVideo: Bool { CommandPlanner.keepsVideo(request.info, settings: request.settings, options: request.options) }

    private func plan(_ attempt: CommandPlanner.Attempt?) throws -> CommandPlan {
        try CommandPlanner.plan(source: request.source, info: request.info, settings: request.settings, options: request.options, chip: chip, attempt: attempt, loudness: lock.withLock { loudness })
    }

    // MARK: - Running ffmpeg

    /// Listens to every sound that is to have a certain loudness.
    private func measure() async throws {
        let sounds = CommandPlanner.soundsToMeasure(source: request.source, info: request.info, settings: request.settings, options: request.options)
        guard let target = request.settings.audio.loudness, !sounds.isEmpty else { return }
        onProgress(ConversionProgress(stage: .measuring))
        for sound in sounds {
            let measured = Loudness(lines: try await run(Loudness.measuring(sound, for: target)))
            lock.withLock { loudness[sound] = measured }
        }
    }

    private func encode(_ plan: CommandPlan, to output: URL, reports: Bool = true) async throws {
        // The encoder of the Mac drops frames when it hears nothing from ffmpeg for a minute, as when the Mac slept during a pause, and ffmpeg
        // calls that a success. What is missing can't be put in afterwards: the film is made once more.
        for isLastTry in [false, true] {
            let progress = ProgressReader(plan, send: reports ? onProgress : nil)
            guard let frames = try await encode(plan, to: output, feeder: nil, onLine: { progress.add($0) }), frames.written != frames.encoded else { return }
            if isLastTry { throw ConversionFailure.frames(written: frames.written, expected: frames.encoded) }
        }
    }

    /// Gives how many frames went into the encoder of the Mac and how many came out of it, when that is what encodes the picture.
    @discardableResult
    private func encode(_ plan: CommandPlan, to output: URL, feeder: FrameFeeder?, onLine: @escaping @Sendable (String) -> Void) async throws -> (encoded: Int, written: Int)? {
        try Task.checkCancellationAsFailure()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChef-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        if let subtitles = plan.subtitleFile {
            try SubtitleFile.utf8Copy(of: subtitles, at: scratch.appendingPathComponent(CommandPlanner.subtitleName(for: subtitles)))
        }
        if let picture = plan.picture {
            // Turned on the way into the film: the longer side is the longer one either way.
            try await tools.prepare(picture, as: scratch.appendingPathComponent(CommandPlanner.pictureName(request.settings.format)), for: plan.outputSize)
        }
        // Only its most talkative report has both numbers; it goes into a file, not among the lines for people. Other encoders put several frames into one.
        let isCounted = plan.arguments.contains { $0.hasSuffix("_videotoolbox") }
        let lines = try await run(plan.arguments + [output.path], in: scratch, environment: isCounted ? ["FFREPORT": "file=report.txt:level=40"] : [:], feeder: feeder, onLine: onLine)
        lock.withLock { log.lines += lines }
        guard isCounted else { return nil }
        let report = (try? Data(contentsOf: scratch.appendingPathComponent("report.txt"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return report.firstMatch(of: /\(video\): (\d+) frames encoded; (\d+) packets muxed/).flatMap { match in Int(match.1).flatMap { encoded in Int(match.2).map { (encoded, $0) } } }
    }

    // MARK: - Many pictures as one film

    private func encode(_ plan: CommandPlan, of shape: FrameShape, to output: URL) async throws {
        let pictures = request.pictures()
        guard !pictures.isEmpty, pictures.count == request.info.pictureCount else { throw ConversionFailure.sourceMissing }
        if let missing = pictures.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) { throw ConversionFailure.picture(name: missing.lastPathComponent) }

        if try await !feed(pictures, plan, of: shape, to: output, developsRaw: false) {
            _ = try await feed(pictures, plan, of: shape, to: output, developsRaw: true)
        }
        // Arguments of one's own may change how many there are.
        guard let expected = plan.frameCount, request.settings.ffmpegArguments == nil, request.settings.format != .animatedWebP else { return }
        let written = (try? await tools.frameCount(of: output)) ?? 0
        if Task.isCancelled { throw ConversionFailure.cancelled }
        // Pictures that stand still are held for a number of frames that may not come out even.
        guard abs(written - expected) <= (expected == pictures.count ? 0 : 1) else { throw ConversionFailure.frames(written: written, expected: expected) }
    }

    /// Reads the pictures and has ffmpeg encode them, side by side. False when the raw files among them have to be developed first.
    private func feed(_ pictures: [URL], _ plan: CommandPlan, of shape: FrameShape, to output: URL, developsRaw: Bool) async throws -> Bool {
        // ffmpeg writes a moving picture only once it has seen all of it: how many went in is what there is to tell.
        let progress = ProgressReader(plan, send: onProgress), countsPictures = request.settings.format.family == .animation
        let feeder = FrameFeeder(pictures, shape: shape, developsRaw: developsRaw, tools: tools) { count in
            if countsPictures { progress.add(pictures: count, of: pictures.count) }
        }
        async let fed = finish(feeder)
        var failure: (any Error)?
        do {
            try await encode(plan, to: output, feeder: feeder) { if !countsPictures { progress.add($0) } }
        } catch {
            failure = error
            feeder.stop()
            // It may not have come to ffmpeg at all: nobody will read what is being written then.
            try? feeder.pipe.fileHandleForReading.close()
        }
        let outcome = await fed
        if Task.isCancelled { throw ConversionFailure.cancelled }
        switch outcome {
        case .needsDeveloping: return false
        // Gone with the disk they were on, or damaged.
        case .unreadable(let file): throw sourcesAreThere ? ConversionFailure.picture(name: file.lastPathComponent) : .sourceMissing
        case .done, .stopped, .refused:
            if let failure { throw failure }
            // ffmpeg was content with fewer pictures than there are, which only arguments of one's own can ask for.
            guard outcome == .done || request.settings.ffmpegArguments != nil else { throw ConversionFailure.encoder(message: "") }
            return true
        }
    }

    /// Runs the feeder; when it gives up, there is nothing left for ffmpeg to do.
    private func finish(_ feeder: FrameFeeder) async -> FrameFeeder.Outcome {
        let outcome = await feeder.run()
        if outcome != .done { lock.withLock { self.feeder === feeder ? process : nil }?.stop() }
        return outcome
    }

    /// Runs ffmpeg, or another of the programs, to its end and gives what it wrote to stderr.
    @discardableResult
    private func run(_ arguments: [String], with tool: URL? = nil, in directory: URL? = nil, environment: [String: String] = [:], feeder: FrameFeeder? = nil, onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [String] {
        try Task.checkCancellationAsFailure()
        let tool = tool ?? tools.ffmpeg
        lock.withLock { log.commands.append(Self.commandLine(arguments, tool: tool.lastPathComponent)) }
        let process = ToolProcess(tool, arguments: arguments, directory: directory, environment: environment, input: feeder?.pipe.fileHandleForReading, breathInterval: breathInterval, onLine: onLine)
        lock.withLock {
            self.process = process
            self.feeder = feeder
            // Paused between two runs: the new one waits as well.
            if isPaused { if let feeder { feeder.pause() } else { process.pause() } }
        }
        let exit = try await process.run()
        // What ffmpeg says about its report is of no use to anybody.
        let lines = exit.errorLines.filter { line in !["ffmpeg started on ", "Report written to ", "Log level: "].contains { line.hasPrefix($0) } }
        lock.withLock {
            self.process = nil
            self.feeder = nil
            if !exit.succeeded { log.lines += lines }
        }
        if Task.isCancelled { throw ConversionFailure.cancelled }
        guard exit.succeeded else { throw ConversionFailure.from(errorLines: lines, status: exit.status) }
        return lines
    }

    /// The command as it could be typed into Terminal.
    static func commandLine(_ arguments: [String], tool: String = "ffmpeg") -> String {
        ([tool] + arguments).map { argument in
            let isPlain = !argument.isEmpty && argument.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_./:=,+%@".contains($0)) }
            return isPlain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    // MARK: - A file under a size

    private func fit(into target: Int64, at output: URL) async throws -> PixelSize? {
        guard let video = request.info.video else { throw ConversionFailure.noVideo }
        let settings = request.settings
        guard let duration = request.duration else { throw ConversionFailure.unreadable }
        guard var budget = TargetSize.budget(
            bytes: target, duration: duration, hasAudio: request.options.audio != .none && !(request.info.audio.isEmpty && request.options.audio == .all),
            audioKilobits: settings.audio.bitRate ?? 128, subtitles: request.info.subtitles.filter(\.isText).count, codec: settings.video.codec
        ) else { throw ConversionFailure.cannotReachSize(bytes: target) }
        let candidates: [Int?] = TargetSize.candidates(
            size: request.options.crop?.size(in: video.size) ?? video.size, maxShortSide: settings.video.maxShortSide, frameRate: min(video.frameRate * min(1, request.speed), settings.video.maxFrameRate ?? .infinity),
            videoBitRate: budget.video, codec: settings.video.codec
        )

        var step = 0, encodes = 0
        while encodes < 3 {
            let shortSide = candidates[step], isLast = step == candidates.count - 1
            let attempt = CommandPlanner.Attempt(videoBitRate: budget.video, audioKilobits: budget.audioKilobits, shortSide: shortSide)
            // Only VideoToolbox has a floor to look for. The last size has nothing after it to fall back on, so it is just tried.
            if [.h264, .hevc].contains(settings.video.codec), !isLast {
                onProgress(ConversionProgress(stage: .trying(shortSide: shortSide)))
                if let sample = try await sampleBitRate(attempt), Double(sample) > Double(budget.video) * Self.sampleAllowance {
                    step += 1
                    continue
                }
            }
            let command = try plan(attempt)
            try await encode(command, to: output)
            encodes += 1
            let bytes = Self.fileSize(output)
            if bytes <= target { return command.outputSize }
            // Over: a smaller picture, and less asked for by as much as it went over.
            budget.video = Int(Double(budget.video) * Double(target) / Double(bytes) * 0.97)
            if !isLast { step += 1 }
        }
        throw ConversionFailure.cannotReachSize(bytes: target)
    }

    /// How far a sample may run over before its size of picture is given up.
    static let sampleAllowance = 1.1

    /// Bits a second the picture takes in a few short samples encoded with those settings.
    private func sampleBitRate(_ attempt: CommandPlanner.Attempt?) async throws -> Int? {
        guard let duration = request.sourceDuration else { return nil }
        let start = request.options.cut?.start ?? 0
        // Many short ones tell more about a whole film; the search for a size runs often and has a second look at the result.
        let (count, longest) = attempt == nil ? (8, 1.0) : (3, 2.0)
        let length = min(longest, duration)
        var bytes: Int64 = 0
        let points = TargetSize.samplePoints(duration: duration, count: count, length: longest)
        for point in points {
            let plan = try CommandPlanner.samplePlan(
                source: request.source, info: request.info, settings: request.settings, options: request.options,
                at: start + point, duration: length, chip: chip, attempt: attempt
            )
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChef-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            try await encode(plan, to: file, reports: false)
            bytes += attempt == nil ? await wholeFileShare(of: file, plan) : Self.fileSize(file)
        }
        return Int(Double(bytes) * 8 / (length / request.speed * Double(points.count)))
    }

    /// What a sample would weigh from the middle of the file. Each sample starts with a key frame, many times the size of
    /// the others, while the whole file has one only every few seconds.
    private func wholeFileShare(of sample: URL, _ plan: CommandPlan) async -> Int64 {
        let size = Self.fileSize(sample)
        guard let rate = plan.frameRate, request.settings.video.codec != .proRes, let packets = try? await tools.packetSizes(of: sample), packets.count > 1 else { return size }
        let others = Double(packets.dropFirst().reduce(0, +)) / Double(packets.count - 1)
        let interval = Double(CommandPlanner.keyFrameInterval(rate))
        return Int64((Double(packets[0]) / interval + others * (interval - 1) / interval) * Double(packets.count))
    }

    /// About how large the new file will be, from a few seconds encoded the same way. Nil when there is no telling
    /// without converting: pictures, animations, sound that keeps everything.
    public func estimatedBytes() async throws -> Int64? {
        let settings = request.settings
        if settings.takesFrames { return try await estimatedFrames().bytes }
        guard let duration = request.duration else { return nil }
        let kept = request.info.fileSize > 0 ? request.info.duration.map { Double(request.info.fileSize) / $0 * duration } : nil
        switch settings.format.family {
        case .image, .animation, .subtitles:
            return nil
        case .audio:
            if let rate = CommandPlanner.track(request.info, options: request.options)?.bitRate, CommandPlanner.keepsSound(request.info, settings: settings, options: request.options) { return Int64(duration * Double(rate) / 8) }
            guard ![.flac, .alac, .wavpack].contains(settings.format) else { return nil }
            if [.wav, .aiff].contains(settings.format) {
                guard let track = request.info.audio.first else { return nil }
                let channels = min(track.channels, settings.audio.channels ?? .max)
                return Int64(duration * Double((settings.audio.sampleRate ?? track.sampleRate) * channels * (track.bitDepth > 16 ? 3 : 2)))
            }
            return Int64(duration * Double(settings.audio.bitRate ?? 192) * 125)
        case .video:
            if keepsVideo { return kept.map { Int64($0) } }
            let sound = settings.video.codec == .proRes ? 1536.0 : Double(settings.audio.bitRate ?? 192)
            let tracks: Double = switch request.options.audio { case .none: 0; case .all: Double(request.info.audio.count); default: 1 }
            switch settings.video.rate {
            case .targetSize(let bytes): return bytes
            case .bitRate(let kilobits): return Int64(duration * (Double(kilobits) + sound * tracks) * 125)
            case .quality:
                // There is no film yet to try a few seconds of.
                guard request.options.sequence == nil, request.options.still == nil else { return nil }
                guard let picture = try await sampleBitRate(nil) else { return nil }
                return Int64(duration * (Double(picture) + sound * tracks * 1000) / 8)
            }
        }
    }

    // MARK: - Pictures out of a film

    private func takeFrames(in folder: URL, by temporary: URL, since started: Date) async throws -> ConversionResult {
        guard tools.arePresent else { throw ConversionFailure.toolMissing }
        let command = try plan(nil), format = request.settings.format, limit = FramesPlanner.limit(request.info, settings: request.settings, options: request.options)
        try await checkRoom(in: folder, for: limit, of: command.outputSize)
        guard mkdir(temporary.path, 0o755) == 0 else { throw ConversionFailure.cannotWrite(folder: folder.path) }

        let name = request.baseName(size: command.outputSize), progress = ProgressReader(command, send: onProgress)
        let lines = try await run(command.arguments + [FramesPlanner.pattern(name, count: limit, format: format)], in: temporary) { progress.add($0) }
        lock.withLock { log.lines += lines }

        let (files, bytes) = Self.pictures(in: temporary, format)
        if Task.isCancelled { throw ConversionFailure.cancelled }
        guard files > 0 else { throw ConversionFailure.noFrames }
        // As many as ffmpeg says it wrote, unless arguments of one's own put them all into one file.
        guard files == progress.last?.frames || request.settings.ffmpegArguments != nil else { throw ConversionFailure.encoder(message: "") }

        // The last picture may be that much before the end without anything being wrong.
        let step = request.info.video.flatMap { video in request.settings.frames.flatMap { FramesPlanner.step($0.mode, frameRate: video.frameRate) } }
        let breaksOffAt = step.flatMap { step in progress.last.flatMap { breakingPoint($0.time + step) } }
        // One moment is one picture: a file, not a folder with a single file in it.
        if case .moment = request.settings.frames?.mode, files == 1 {
            let file = try OutputPlacement.place(temporary.appendingPathComponent(FramesPlanner.fileName(1, name, count: limit, format: format)), base: name, fileExtension: format.fileExtension, folder: folder)
            rmdir(temporary.path)
            return ConversionResult(file: file, bytes: bytes, seconds: Date().timeIntervalSince(started), size: command.outputSize)
        }
        let file = try OutputPlacement.place(temporary, base: name, fileExtension: "", folder: folder)
        return ConversionResult(file: file, bytes: bytes, seconds: Date().timeIntervalSince(started), size: command.outputSize, breaksOffAt: breaksOffAt, pictureCount: files)
    }

    /// How many there are, and all their bytes.
    private static func pictures(in folder: URL, _ format: OutputFormat) -> (files: Int, bytes: Int64) {
        // Disks that can't hold extended attributes get a second file for them, "._Film-0001.png".
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix("._") && $0.hasSuffix("." + format.fileExtension) }
        return (names.count, names.reduce(0) { $0 + fileSize(folder.appendingPathComponent($1)) })
    }

    /// Before anything is written: whether it fits on the disk, and whether somebody has to agree to so much.
    private func checkRoom(in folder: URL, for limit: Int?, of size: PixelSize?) async throws {
        let free = OutputPlacement.freeBytes(in: folder) ?? .max
        // No picture is larger than its pixels as they are. Most films are settled by that, without trying anything.
        let pixel = [.jpeg, .webp].contains(request.settings.format) ? 3 : request.settings.frames?.keepsDepth == true ? 8 : 4, each = Int64((size?.pixels ?? 0) * pixel + 100_000)
        let fits = { (files: Int) in files <= FrameEstimate.mostFiles && Int64(files) * each <= min(FrameEstimate.mostBytes, free) }
        if let limit, fits(limit) { return }
        // Counting takes a moment, trying some of them several times as long.
        let files = try await countedFrames()
        if let files, fits(files) { return }
        let estimate = try await estimatedFrames(files)
        if let bytes = estimate.bytes, bytes > free { throw ConversionFailure.noRoom(needed: bytes, free: free) }
        if estimate.isLarge, !request.isConfirmed { throw ConversionFailure.needsConfirmation(files: estimate.files, bytes: estimate.bytes) }
    }

    /// How many pictures it will be and how large all of them, from a few that are made the same way.
    public func estimatedFrames() async throws -> FrameEstimate {
        guard tools.arePresent, sourcesAreThere else { return FrameEstimate(files: nil, bytes: nil) }
        return try await estimatedFrames(try await countedFrames())
    }

    /// Nil for scenes, which nobody can count before.
    private func countedFrames() async throws -> Int? {
        let info = request.info, parts = FramesPlanner.parts(request.options)
        guard let frames = request.settings.frames, let video = info.video else { return nil }
        switch frames.mode {
        case .scenes: return nil
        case .moment: return 1
        case .keyFrames: return try await tools.keyFrameCount(of: request.source, info, in: parts)
        case .every, .oneIn, .perSecond:
            // The sound may go on after the picture: the file itself knows better than its length. Halves of an interlaced picture may lie there by themselves.
            let inFile = parts == nil && !video.isInterlaced ? try await tools.frameCount(of: request.source, stream: video.index) : nil
            return FramesPlanner.count(info, settings: request.settings, options: request.options, inFile: inFile == 0 ? nil : inFile)
        }
    }

    private func estimatedFrames(_ files: Int?) async throws -> FrameEstimate {
        let info = request.info, settings = request.settings, options = request.options
        guard let frames = settings.frames, let video = info.video else { return FrameEstimate(files: nil, bytes: nil) }
        guard let files, files > 0 else { return FrameEstimate(files: files, bytes: nil) }
        let duration = info.duration ?? Double(files) / video.frameRate

        // Fewer said too little about films whose scenes differ.
        let count = min(12, files), folder = FileManager.default.temporaryDirectory.appendingPathComponent("FormatChef-\(UUID().uuidString)")
        var moments = FramesPlanner.samplePoints(count, duration: duration, options: options)
        if case .moment(let second) = frames.mode { moments = [second] }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var one = settings, whole = options
        (whole.cut, whole.parts) = (nil, nil)
        let commands = try moments.enumerated().map { number, moment in
            one.frames?.mode = .moment(moment)
            return try CommandPlanner.plan(source: request.source, info: info, settings: one, options: whole, chip: chip).arguments + [FramesPlanner.pattern(String(number), count: 1, format: settings.format)]
        }
        await withTaskGroup(of: Void.self) { group in
            for lane in 0..<4 {
                group.addTask { [tools] in
                    for number in stride(from: lane, to: commands.count, by: 4) where !Task.isCancelled {
                        _ = try? await ToolProcess(tools.ffmpeg, arguments: commands[number], directory: folder).run()
                    }
                }
            }
        }
        try Task.checkCancellationAsFailure()
        let tried = Self.pictures(in: folder, settings.format)
        return FrameEstimate(files: files, bytes: tried.files > 0 ? tried.bytes * Int64(files) / Int64(tried.files) : nil)
    }

    // MARK: - Pictures

    private func convertPicture(to output: URL) async throws -> PixelSize {
        var settings = request.settings.image
        let info = request.info, format = request.settings.format, crop = request.options.crop
        // One that already is what is asked for isn't made worse.
        if let limit = settings.maxBytes, settings.keepsMetadata, settings.resize == .original, crop == nil, info.fileSize <= limit, let size = info.imageSize, Self.isOfKind(format, request.source) {
            try ImageConverter.write(try Data(contentsOf: request.source), to: output)
            return size
        }
        if format != .jxl, tools.arePresent, let size = info.imageSize, JPEGXL.unpacks(info, settings: request.settings, crop: crop) {
            // What can't be had back after all is encoded like any other picture.
            do {
                try await run(JPEGXL.unpacking(request.source) + [output.path], with: tools.djxl)
                if ImageConverter.inspect(output) != nil { return size }
            } catch ConversionFailure.encoder {}
        }

        let folder = try MediaTools.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var source = request.source
        if info.needsDecoding == true || info.isDrawing == true {
            if info.isDrawing == true, let size = info.imageSize {
                // Drawn so large that the part comes out at the size asked for.
                let part = crop?.size(in: size) ?? size
                let wanted = ImageConverter.outputSize(of: part, resize: format.isIcon && settings.resize == .original ? .longSide(IconFile.largestSide(format)) : settings.resize, enlarges: true)
                source = try await tools.readable(source, info, longSide: Int((Double(size.longSide) * Double(wanted.longSide) / Double(part.longSide)).rounded()), in: folder)
                settings.resize = .original
            } else {
                source = try await tools.readable(source, info, in: folder)
            }
        }
        if let limit = settings.maxBytes { return try await fit(source, into: limit, settings, to: output, in: folder) }
        return try await write(source, settings, to: output, in: folder)
    }

    private func write(_ source: URL, _ settings: ImageSettings, to output: URL, in folder: URL) async throws -> PixelSize {
        let format = request.settings.format, crop = request.options.crop
        if format == .jxl { return try await writeJPEGXL(source, settings, to: output, in: folder) }
        if format == .avif, makesAVIF { return try await writeAVIF(source, settings, to: output, in: folder) }
        return try await Task.detached(priority: .userInitiated) {
            try ImageConverter.convert(source, to: output, format: format, settings: settings, crop: crop)
        }.value
    }

    /// The best quality, or else the largest picture, that stays under so many bytes.
    private func fit(_ source: URL, into limit: Int64, _ settings: ImageSettings, to output: URL, in folder: URL) async throws -> PixelSize {
        let format = request.settings.format, crop = request.options.crop
        guard let whole = request.info.isDrawing == true ? ImageConverter.inspect(source)?.imageSize : request.info.imageSize else { throw ConversionFailure.unreadable }
        let full = ImageConverter.outputSize(of: crop?.size(in: whole) ?? whole, resize: settings.resize)
        // Read once for each size, however often it is written.
        var writer: (side: Int, writer: PictureWriter)?
        let data = try await PictureSize.fit(under: limit, isLossless: format.isLossless) { quality, scale in
            try Task.checkCancellationAsFailure()
            var smaller = settings
            (smaller.quality, smaller.lossless) = (quality, nil)
            let side = max(1, Int((Double(full.longSide) * scale).rounded()))
            if scale < 1 { smaller.resize = .longSide(side) }
            if format == .jxl {
                let file = folder.appendingPathComponent("try.jxl")
                _ = try await writeJPEGXL(source, smaller, to: file, in: folder)
                return try Data(contentsOf: file)
            }
            if format == .avif, makesAVIF {
                let file = folder.appendingPathComponent("try.avif")
                _ = try await writeAVIF(source, smaller, to: file, in: folder)
                return try Data(contentsOf: file)
            }
            if writer?.side != side { writer = (side, try PictureWriter(source, format: format, settings: smaller, crop: crop)) }
            let current = writer!.writer
            return try await Task.detached(priority: .userInitiated) { try current.data(quality: quality).data }.value
        }
        guard let data else { throw ConversionFailure.pictureCannotReachSize(bytes: limit) }
        try ImageConverter.write(data, to: output)
        return ImageConverter.inspect(output)?.imageSize ?? full
    }

    private static func isOfKind(_ format: OutputFormat, _ file: URL) -> Bool {
        guard let type = ImageConverter.typeIdentifier(format), let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return false }
        return CGImageSourceGetType(source) as String? == type
    }

    private func writeJPEGXL(_ source: URL, _ settings: ImageSettings, to output: URL, in folder: URL) async throws -> PixelSize {
        guard tools.arePresent else { throw ConversionFailure.toolMissing }
        let crop = request.options.crop
        if let size = request.info.imageSize, JPEGXL.packs(source, settings: settings, crop: crop) {
            // A few JPEGs can't be packed, such as those with four inks: their pixels are kept instead.
            do {
                try await run(JPEGXL.packing(source, keepsMetadata: settings.keepsMetadata) + [output.path], with: tools.cjxl)
                guard settings.keepsMetadata else { return size }
                // Somebody may throw the original away for this: it is unpacked once to see that it is the same file.
                let back = folder.appendingPathComponent("back.jpg")
                try await run(JPEGXL.unpacking(output) + [back.path], with: tools.djxl)
                if FileManager.default.contentsEqual(atPath: source.path, andPath: back.path) { return size }
            } catch ConversionFailure.encoder {}
        }
        let (arguments, size) = try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let picture = try ImageConverter.read(source, settings: settings, crop: crop)
                return (try JPEGXL.pixels(of: picture, settings: settings, in: folder), picture.size)
            }
        }.value
        try await run(arguments + [output.path], with: tools.cjxl)
        return size
    }

    private func writeAVIF(_ source: URL, _ settings: ImageSettings, to output: URL, in folder: URL) async throws -> PixelSize {
        guard tools.arePresent else { throw ConversionFailure.toolMissing }
        let crop = request.options.crop
        let parts = try await Task.detached(priority: .userInitiated) {
            try autoreleasepool { try AVIF.parts(of: ImageConverter.read(source, settings: settings, crop: crop), settings: settings, in: folder) }
        }.value
        // The encoder takes many times the size of the picture: large ones wait here until there is room.
        while !memory.take(parts.memory) {
            try Task.checkCancellationAsFailure()
            try? await Task.sleep(for: .milliseconds(50))
        }
        defer { memory.give(parts.memory) }
        let colour = folder.appendingPathComponent("colour.avif"), alpha = folder.appendingPathComponent("alpha.avif")
        try await run(parts.colour + [colour.path], environment: AVIF.environment)
        if let arguments = parts.alpha { try await run(arguments + [alpha.path], environment: AVIF.environment) }
        try ImageConverter.write(try AVIF.file(colour: Data(contentsOf: colour), alpha: parts.alpha == nil ? nil : Data(contentsOf: alpha), parts: parts), to: output)
        return parts.size
    }

    private static func copyDates(from original: URL, to file: URL) {
        var file = file
        // The address may still hold what was read when the file came into the list.
        guard let dates = try? URL(fileURLWithPath: original.path).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { return }
        var values = URLResourceValues()
        values.creationDate = dates.creationDate
        values.contentModificationDate = dates.contentModificationDate
        try? file.setResourceValues(values)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        var info = stat()
        return stat(url.path, &info) == 0 ? Int64(info.st_size) : 0
    }
}

/// Turns ffmpeg's lines into progress, off the main thread.
private final class ProgressReader: @unchecked Sendable {
    private let plan: CommandPlan
    private let send: (@Sendable (ConversionProgress) -> Void)?
    private let lock = NSLock()
    private var parser = ProgressParser()
    private var pace = Pace()
    /// When it was last said how many pictures went in.
    private var saidAt = 0.0
    private var report: ProgressParser.Report?

    /// The last thing ffmpeg said about how far it is.
    var last: ProgressParser.Report? { lock.withLock { report } }

    init(_ plan: CommandPlan, send: (@Sendable (ConversionProgress) -> Void)?) {
        self.plan = plan
        self.send = send
    }

    func add(_ line: String) {
        let progress: ConversionProgress? = lock.withLock {
            guard let report = parser.add(line) else { return nil }
            self.report = report
            return ConversionProgress(report, duration: plan.duration, frameRate: plan.frameRate, pace: &pace, now: ProcessInfo.processInfo.systemUptime)
        }
        if let progress { send?(progress) }
    }

    func add(pictures: Int, of all: Int) {
        guard let duration = plan.duration else { return }
        let progress: ConversionProgress? = lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - saidAt >= 0.5 else { return nil }
            saidAt = now
            let report = ProgressParser.Report(time: duration * Double(pictures) / Double(all), bytes: 0, isLast: false)
            var progress = ConversionProgress(report, duration: duration, pace: &pace, now: now)
            progress.expectedBytes = nil
            return progress
        }
        if let progress { send?(progress) }
    }
}

extension Task where Success == Never, Failure == Never {
    static func checkCancellationAsFailure() throws {
        if isCancelled { throw ConversionFailure.cancelled }
    }
}
