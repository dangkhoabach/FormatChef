import FormatChefCore
import Foundation

/// FormatChef in Terminal and in scripts: the same queue, presets and programs, without a window.
/// The program inside the app runs it when `Resources/formatchef` starts it that way.
@MainActor
struct CommandLineTool {
    static let argument = "--command-line"

    static let help = """
    Usage: formatchef <files> [--to <format> | --preset <name>] [options]

    Converts files with FormatChef. The new ones go next to the originals, which
    are never changed. Without a format or preset, each file gets what new files
    of its kind get in the app. Folders work too.

      -t, --to <format>     mp4, mkv, webm, gif, mp3, flac, jpg, png, ico, srt, …
      -p, --preset <name>   a preset of the app, or one of your own
      -o, --output <folder> where the new files go
      -q, --quality <how>   videos: low, standard, high, best; pictures: 1 to 100
          --bit-rate <kbps> of the sound
          --size <pixels>   short side of a video, longest side of a picture
          --under <size>    at most this large: 10MB, 500KB
          --at <time>       the moment of a video that becomes a picture: 90, 1:30
          --track <number>  which subtitles of a file that has several
          --keep-dates      the new file gets the dates of the original
      -y, --yes             agrees to writing a great many pictures
          --quiet           says nothing but what went wrong
      -l, --list            shows all formats and presets
      -h, --help            shows this
          --version         shows the version

    Each new file is written to the standard output, one in a line. Ends with 0
    when everything went well, 1 when a file failed, 2 when something was typed wrong.

    Examples:
      formatchef film.mov --to mp4
      formatchef *.heic --to jpg --quality 90 --output ~/Desktop
      formatchef talk.mp4 --preset under-25-mb
      formatchef film.mkv --to jpg --at 1:30
    """

    var tools = AppPaths.tools
    /// Each running program has a list of its own of the unfinished files: the app looks after its own.
    var support = AppPaths.support.appendingPathComponent("CommandLine", isDirectory: true)
    var presets = Preset.builtIn + PresetStore.shared.own
    var usual: (MediaKind) -> Preset = { QueueController.usualPreset(for: $0, settings: .shared, presets: .shared) }
    /// Whether somebody is watching: then it says how far it is.
    var isWatched = isatty(FileHandle.standardError.fileDescriptor) == 1
    var write: (String) -> Void = { print($0); fflush(stdout) }
    var complain: (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) }

    /// Never comes back.
    static func start(_ arguments: [String]) -> Never {
        // In English, whatever the app speaks: scripts read it.
        UserDefaults.standard.setVolatileDomain(["languagePreference": AppLocale.en.rawValue], forName: UserDefaults.argumentDomain)
        Task { exit(await CommandLineTool().run(arguments)) }
        // Drawings are drawn by WebKit, which needs more than a dispatch queue.
        while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    func run(_ arguments: [String]) async -> Int32 {
        let request: CommandLineRequest
        do {
            request = try CommandLineRequest(arguments)
            _ = try request.named(among: presets)
        } catch {
            complain("formatchef: \((error as? CommandLineRequest.Mistake)?.message ?? "\(error)")\nformatchef --help shows how it is used.\n")
            return 2
        }
        switch request.action {
        case .help: write(Self.help); return 0
        case .version: write("FormatChef \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")"); return 0
        case .list: list(); return 0
        case .convert: return await convert(request)
        }
    }

    private func list() {
        let titles: [(OutputFormat.Family, String)] = [(.video, "Video"), (.audio, "Sound"), (.animation, "Moving pictures"), (.image, "Pictures"), (.subtitles, "Subtitles")]
        write("Formats, for --to")
        for (family, title) in titles {
            var names: [String] = []
            for format in OutputFormat.formats(family) { let name = format == .alac || format == .apng ? format.rawValue : format.fileExtension; if !names.contains(name) { names.append(name) } }
            write("  \(title.padding(toLength: 17, withPad: " ", startingAt: 0))\(names.joined(separator: ", "))")
        }
        write("\nPresets, for --preset")
        let width = (presets.map { $0.isBuiltIn ? $0.id.count : $0.name.count }.max() ?? 0) + 2
        for preset in presets {
            let name = preset.isBuiltIn ? preset.id : preset.name
            write("  \(name.padding(toLength: width, withPad: " ", startingAt: 0))\(preset.isBuiltIn ? "\(preset.name): " : "")\(Words.summary(preset.settings))")
        }
    }

    private func convert(_ request: CommandLineRequest) async -> Int32 {
        var hasFailed = false
        func fail(_ name: String, _ reason: String) {
            hasFailed = true
            complain("\(isWatched ? "\r\u{1B}[K" : "")\(name): \(reason)\n")
        }
        var folder: URL?
        if let output = request.output {
            let chosen = URL(fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
            do { try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true) } catch {
                complain("formatchef: \(output): \(error.localizedDescription)\n")
                return 2
            }
            folder = chosen
        }
        let files = FileIntake.files(from: request.files.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }).map(\.standardizedFileURL)
        if files.isEmpty { complain("formatchef: there is nothing in there to convert.\n"); return 1 }

        let list = support.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier).json")
        defer { try? FileManager.default.removeItem(at: list) }
        clearUp()
        let queue = ConversionQueue(tools: tools, temporaryFiles: TemporaryFiles(list: list), lists: SequenceLists(folder: support.appendingPathComponent("Sequences", isDirectory: true)))
        queue.keepsDates = request.keepsDates
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Converting files")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let stop = StopSignal()
        defer { stop.sources.forEach { $0.cancel() } }

        var jobs: [ConversionJob] = []
        for file in files where stop.number == nil {
            guard FileManager.default.fileExists(atPath: file.path) else { fail(file.lastPathComponent, "There is no such file."); continue }
            do {
                let info = try await tools.inspect(file)
                let preset = try request.settings(for: info, presets: presets, usual: usual(info.kind))
                let track = try request.subtitleTrack(of: info, for: preset.settings)
                jobs += queue.add([file], preset: preset, folder: folder, origin: .shortcut, subtitleTrack: track)
            } catch let mistake as CommandLineRequest.Mistake {
                fail(file.lastPathComponent, mistake.message)
            } catch {
                fail(file.lastPathComponent, reason(error as? ConversionFailure ?? .unreadable))
            }
        }
        var left = jobs
        while !left.isEmpty, stop.number == nil {
            for job in left where job.hasEnded {
                switch job.state {
                case .ready where job.needsConfirmation && request.agrees:
                    queue.confirm(job.id)
                    queue.start([job.id])
                    continue
                case .ready where job.needsConfirmation:
                    fail(job.name, Words.pictures(job.frames?.files ?? 0, job.frames?.bytes) + " would be written. Add --yes if you want them.")
                case .ready: fail(job.name, job.lacksRoom ? Words.lacksRoom(job) : Words.misfit(job))
                case .done(let result):
                    if isWatched, !request.isQuiet { complain("\r\u{1B}[K") }
                    if !request.isQuiet { write(result.file.path) }
                    if let seconds = result.breaksOffAt { fail(job.name, Words.breaksOff(at: seconds)) }
                case .failed(let failure), .unusable(let failure): fail(job.name, reason(failure))
                default: fail(job.name, reason(.cancelled))
                }
                left.removeAll { $0 === job }
            }
            if isWatched, !request.isQuiet, let job = left.first(where: \.isActive) ?? left.first {
                let time = job.progress.secondsLeft.map { ", \(Words.duration($0)) left" } ?? "", more = left.count > 1 ? " and \(left.count - 1) more" : ""
                complain("\r\u{1B}[K\(Words.percent(job.progress.fraction)) \(job.name)\(time)\(more)")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let number = stop.number {
            // Nothing half written stays behind.
            await queue.shutDown()
            if isWatched, !request.isQuiet { complain("\r\u{1B}[K") }
            return 128 + number
        }
        return hasFailed ? 1 : 0
    }

    /// The words of the window, but for what points at something in the window.
    private func reason(_ failure: ConversionFailure) -> String {
        if case .cannotWrite(let folder) = failure { return "Nothing can be written in “\((folder as NSString).lastPathComponent)”. Choose another folder with --output." }
        return Words.reason(failure)
    }

    /// What others left behind that were killed.
    private func clearUp() {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for file in (try? FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? [] {
            guard let process = pid_t(file.deletingPathExtension().lastPathComponent), kill(process, 0) != 0 else { continue }
            TemporaryFiles(list: file).removeLeftovers()
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Control-C and the like: remembered, so what runs can be put away first.
@MainActor
private final class StopSignal {
    private(set) var number: Int32?
    private(set) var sources: [any DispatchSourceSignal] = []

    init() {
        guard !AppPaths.isTestHost else { return }
        sources = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.number = number } }
            source.resume()
            return source
        }
    }
}
