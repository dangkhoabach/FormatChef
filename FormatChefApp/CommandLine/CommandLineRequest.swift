import FormatChefCore
import Foundation

/// What was typed after `formatchef`.
struct CommandLineRequest: Equatable {
    enum Action: Equatable { case convert, list, help, version }

    /// What was typed wrong, in a sentence.
    struct Mistake: Error, Equatable { var message: String }

    var action = Action.convert
    var files: [String] = []
    var format: String?
    var preset: String?
    var output: String?
    var quality: String?
    var bitRate: Int?
    var size: Int?
    var under: Int64?
    /// The second of a video that becomes a picture.
    var moment: Double?
    /// Which of a file's subtitles, counted from 1.
    var track: Int?
    var keepsDates = false
    var agrees = false
    var isQuiet = false

    init(_ arguments: [String]) throws {
        var left = arguments[...], onlyFiles = false
        while let word = left.popFirst() {
            guard !onlyFiles, word.hasPrefix("-"), word != "-" else { files.append(word); continue }
            var (name, given): (String, String?) = (word, nil)
            if word.hasPrefix("--"), let equals = word.firstIndex(of: "=") { (name, given) = (String(word[..<equals]), String(word[word.index(after: equals)...])) }
            func value() throws -> String {
                guard let value = given ?? left.popFirst(), !value.isEmpty else { throw Mistake(message: "\(name) needs a value after it.") }
                return value
            }
            func number() throws -> Int {
                let text = try value()
                guard let number = Int(text), number > 0 else { throw Mistake(message: "\(name) needs a number, not “\(text)”.") }
                return number
            }
            switch name {
            case "--": onlyFiles = true
            case "-t", "--to": format = try value().lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            case "-p", "--preset": preset = try value()
            case "-o", "--output": output = try value()
            case "-q", "--quality": quality = try value().lowercased()
            case "--bit-rate": bitRate = try number()
            case "--size": size = try number()
            case "--under":
                let text = try value()
                guard let bytes = Self.bytes(text) else { throw Mistake(message: "--under needs a size such as 10MB or 500KB, not “\(text)”.") }
                under = bytes
            case "--at":
                let text = try value()
                guard let second = Timecode.seconds(text) else { throw Mistake(message: "--at needs a time such as 90 or 1:30, not “\(text)”.") }
                moment = second
            case "--track": track = try number()
            case "--keep-dates": keepsDates = true
            case "-y", "--yes": agrees = true
            case "--quiet": isQuiet = true
            case "-l", "--list": action = .list
            case "-h", "--help": action = .help
            case "--version": action = .version
            default: throw Mistake(message: "There is no option \(name).")
            }
        }
        if arguments.isEmpty { action = .help }
        guard action == .convert else { return }
        if files.isEmpty { throw Mistake(message: "Which files? Name at least one.") }
        if format != nil, preset != nil { throw Mistake(message: "Use either --to or --preset.") }
        if let format, Self.formats(format).isEmpty { throw Mistake(message: "FormatChef doesn't write “\(format)”. formatchef --list shows what it does.") }
        if let quality, VideoQuality(rawValue: quality) == nil, !(Int(quality).map { (1...100).contains($0) } ?? false) { throw Mistake(message: "--quality is low, standard, high or best for a video, and 1 to 100 for a picture.") }
    }

    /// "10MB", "1.5 mb", "500k"; a number by itself counts bytes.
    static func bytes(_ text: String) -> Int64? {
        let text = text.lowercased().replacingOccurrences(of: " ", with: ""), digits = text.prefix { $0.isNumber || $0 == "." }
        guard let number = Double(digits), number > 0, let unit = ["": 1.0, "b": 1, "k": 1000, "kb": 1000, "m": 1_000_000, "mb": 1_000_000, "g": 1_000_000_000, "gb": 1_000_000_000][String(text.dropFirst(digits.count))], number * unit < 1e15 else { return nil }
        return Int64(number * unit)
    }

    /// What goes by that name: several where a picture and a moving one share it.
    static func formats(_ name: String) -> [OutputFormat] {
        let others = ["tif": "tiff", "heif": "heic", "j2k": "jp2", "aif": "aiff", "oga": "ogg", "jpeg-xl": "jxl", "matroska": "mkv", "quicktime": "mov"]
        let name = others[name] ?? name
        // Who says "png" doesn't mean a moving one, nor one that loses nothing with "m4a".
        return OutputFormat.allCases.filter { $0.rawValue.lowercased() == name || $0.fileExtension == name && $0 != .apng && $0 != .alac }
    }

    /// The preset asked for by name; nil when none was. A name nobody knows is typed wrong, whatever the files are.
    func named(among presets: [Preset]) throws -> Preset? {
        guard let preset else { return nil }
        guard let known = presets.first(where: { $0.id == preset }) ?? presets.first(where: { $0.name.localizedCaseInsensitiveCompare(preset) == .orderedSame }) else {
            throw Mistake(message: "There is no preset “\(preset)”. formatchef --list shows them.")
        }
        return known
    }

    /// The settings for one file, or what is wrong with the choice.
    func settings(for info: MediaInfo, presets: [Preset], usual: Preset) throws -> Preset {
        var chosen = try named(among: presets) ?? usual
        if let format {
            let named = Self.formats(format)
            // "webp" is a moving one only for what moves.
            if let fitting = named.first(where: { $0.accepts(info) }) {
                chosen = Self.preset(for: fitting)
            } else if let picture = named.first(where: FramesPlanner.formats.contains), info.video != nil, info.pictureCount == nil {
                // What moves gives one picture of itself. Its first moments are often black.
                let second = moment ?? min(5, (info.duration ?? 0) / 2).rounded(.down)
                chosen = Preset(id: picture.rawValue, name: picture.name, settings: ConversionSettings(format: picture, image: ImageSettings(quality: 90), frames: FrameSettings(mode: .moment(second))))
            } else {
                throw Mistake(message: "it can't become \(format.uppercased())")
            }
        }
        var settings = chosen.settings
        guard settings.accepts(info) else { throw Mistake(message: "it can't become \(settings.format.name)") }
        if moment != nil, settings.frames?.mode != moment.map({ .moment($0) }) { throw Mistake(message: "--at is for a picture out of a video: --to jpg, png, tiff") }
        let family = settings.format.family
        if let quality {
            if let words = VideoQuality(rawValue: quality), family == .video { settings.video.rate = .quality(words) } else if let number = Int(quality), family == .image { settings.image.quality = number } else {
                throw Mistake(message: family == .video ? "--quality is low, standard, high or best for a video" : family == .image ? "--quality is 1 to 100 for a picture" : "--quality is for videos and pictures; sound has --bit-rate")
            }
        }
        if let bitRate { settings.audio.bitRate = bitRate }
        if let size {
            switch family {
            case .video: settings.video.maxShortSide = size
            case .animation: settings.animation.maxLongSide = size
            case .image: settings.image.resize = .longSide(size)
            default: throw Mistake(message: "--size is for videos and pictures")
            }
        }
        if let under {
            switch family {
            case .video where settings.video.codec != .proRes && settings.video.codec != .copy: settings.video.rate = .targetSize(under)
            case .image where !settings.takesFrames && !settings.format.isIcon: settings.image.maxBytes = under
            default: throw Mistake(message: "--under is for videos and pictures")
            }
        }
        // What was asked for besides has to be done, also to a film that would fit as it is.
        if quality != nil || size != nil || under != nil { settings.video.keepsMatchingVideo = false }
        return settings == chosen.settings ? chosen : Preset(id: chosen.id, name: chosen.name, settings: settings)
    }

    /// ffmpeg's number of the subtitles asked for with --track; nil for the first there are.
    func subtitleTrack(of info: MediaInfo, for settings: ConversionSettings) throws -> Int? {
        guard let track else { return nil }
        guard settings.format.family == .subtitles else { throw Mistake(message: "--track is for subtitles: --to srt, vtt, ass") }
        guard track <= info.subtitles.count else { throw Mistake(message: "it has \(info.subtitles.count == 1 ? "one subtitle track" : "\(info.subtitles.count) subtitle tracks"), not \(track)") }
        guard info.subtitles[track - 1].isText else { throw Mistake(message: "its subtitle track \(track) is pictures of text, which can't become \(settings.format.name)") }
        return info.subtitles[track - 1].index
    }

    private static func preset(for format: OutputFormat) -> Preset {
        let usual = Preset.initial(for: .video)
        if [.mov, .mkv, .ts].contains(format) {
            var settings = usual.settings
            settings.setFormat(format)
            return Preset(id: format.rawValue, name: format.name, settings: settings)
        }
        return Preset.builtIn.first { $0.settings.format == format && !$0.settings.takesFrames && !$0.isUnderASize } ?? Preset(id: format.rawValue, name: format.name, settings: ConversionSettings(format: format))
    }
}
