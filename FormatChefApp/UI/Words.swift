import FormatChefCore
import Foundation
import SwiftUI

/// Sizes, lengths, names of formats and reasons, in the language of the app.
@MainActor
enum Words {
    private static var locale: Locale { AppLocale.selected.locale }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    /// "2 min 10 s": how long something still takes, not to the second when it takes hours.
    static func duration(_ seconds: Double) -> String {
        let seconds = max(1, seconds)
        // Above ten minutes the seconds only flicker.
        let rounded = seconds >= 600 ? (seconds / 60).rounded(.up) * 60 : seconds.rounded(.up)
        return Duration.seconds(rounded).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale)).replacingOccurrences(of: ", ", with: " ")
    }

    static func percent(_ fraction: Double) -> String {
        // Never "100%" for what is still being written.
        min(0.99, max(0, fraction)).formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down).locale(locale))
    }

    static func number(_ value: Double, digits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
    }

    // MARK: - What a file is

    static func codec(_ name: String) -> String {
        switch name {
        case "h264": "H.264"
        case "hevc": "HEVC"
        case "mpeg4", "msmpeg4v2", "msmpeg4v3": "MPEG-4"
        case "mpeg2video": "MPEG-2"
        case "mpeg1video": "MPEG-1"
        case "prores": "ProRes"
        case "dnxhd": "DNxHD"
        case "mjpeg": "Motion JPEG"
        case "wmv1", "wmv2", "wmv3", "vc1": "WMV"
        case "theora": "Theora"
        case "opus": "Opus"
        case "vorbis": "Vorbis"
        case "ac3": "Dolby Digital"
        case "eac3": "Dolby Digital Plus"
        case "wmav1", "wmav2", "wmapro": "WMA"
        case _ where name.hasPrefix("pcm_"): "PCM"
        default: name.uppercased()
        }
    }

    static func channels(_ count: Int) -> String {
        switch count {
        case 1: String(localized: "Mono", bundle: AppLocale.bundle)
        case 2: String(localized: "Stereo", bundle: AppLocale.bundle)
        case 6: "5.1"
        case 8: "7.1"
        default: "\(count)"
        }
    }

    static func size(_ size: PixelSize) -> String { "\(size.width) × \(size.height)" }

    /// "MOV · HEVC 10-bit · 3840 × 2160 · 12:04"
    static func summary(_ info: MediaInfo, of file: URL, showsLength: Bool = true) -> String {
        var parts = [file.pathExtension.uppercased()]
        if info.kind == .image {
            if let size = info.imageSize { parts.append(Self.size(size)) }
        } else {
            if let video = info.video {
                parts.append(codec(video.codec) + (video.bitDepth > 8 ? " \(video.bitDepth)-bit" : "") + (video.isHDR ? " HDR" : ""))
                parts.append(size(video.size))
            } else if let audio = info.audio.first {
                if !info.formatIs(audio.codec, file) { parts.append(codec(audio.codec)) }
                parts.append("\(number(Double(audio.sampleRate) / 1000)) kHz")
                parts.append(channels(audio.channels))
            }
            if showsLength, let duration = info.duration { parts.append(Timecode.text(duration, isRough: true)) }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Of joined files how many there are, and how long they are together.
    static func summary(_ job: ConversionJob, _ info: MediaInfo) -> String {
        if let number = job.options.partNumber, let cut = job.options.cut {
            return [String(localized: "Part \(number)", bundle: AppLocale.bundle), range(cut), summary(info, of: job.source, showsLength: false)].joined(separator: " · ")
        }
        guard job.isJoined else { return summary(info, of: job.source) }
        let length = info.duration.map { Timecode.text($0, isRough: true) }
        return [String(localized: "\(job.options.joined.count) files, joined", bundle: AppLocale.bundle), info.video.map { size($0.size) }, length].compactMap { $0 }.joined(separator: " · ")
    }

    /// "0:30 – 1:00"
    static func range(_ cut: TimeRangeCut) -> String { "\(Timecode.text(cut.start, isRough: true)) – \(Timecode.text(cut.end, isRough: true))" }

    static func track(_ track: AudioStream, number: Int) -> String {
        let language = track.language.flatMap { $0 == "und" ? nil : locale.localizedString(forLanguageCode: $0) }
        return (["\(number)", track.title, language, codec(track.codec), channels(track.channels)] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - What it becomes

    static func codec(_ codec: VideoCodec) -> String {
        switch codec {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .proRes: "ProRes 422"
        case .copy: String(localized: "As it is", bundle: AppLocale.bundle)
        }
    }

    /// "MP4 · H.264 · AAC"
    static func summary(_ settings: ConversionSettings) -> String {
        switch settings.format.family {
        case .video:
            if settings.video.codec == .copy { return settings.format.name + " · " + String(localized: "nothing encoded", bundle: AppLocale.bundle) }
            var parts = [settings.format.name, codec(settings.video.codec)]
            if let side = settings.video.maxShortSide { parts.append("\(side)p") }
            parts.append(settings.format == .webm ? "Opus" : settings.video.codec == .proRes ? "PCM" : "AAC")
            return (parts + [loudness(settings), speed(settings), own(settings)].compactMap { $0 }).joined(separator: " · ")
        case .audio:
            return [settings.format.name, settings.audio.bitRate.flatMap { settings.format.isLossless ? nil : "\($0) kbps" }, loudness(settings), speed(settings), own(settings)]
                .compactMap { $0 }.joined(separator: " · ")
        case .animation:
            return (["\(settings.format.name)", "\(settings.animation.maxLongSide) px", "\(number(settings.animation.frameRate)) fps"] + [speed(settings), own(settings)].compactMap { $0 }).joined(separator: " · ")
        case .image:
            var parts = [settings.format.name]
            switch settings.image.resize {
            case .original: break
            case .longSide(let side): parts.append("\(side) px")
            case .percent(let percent): parts.append("\(percent)%")
            }
            if settings.format == .jxl, settings.image.lossless == true {
                parts.append(String(localized: "nothing lost", bundle: AppLocale.bundle))
            } else if !settings.format.isLossless { parts.append(String(localized: "quality \(settings.image.quality)", bundle: AppLocale.bundle)) }
            return parts.joined(separator: " · ")
        }
    }

    private static func speed(_ settings: ConversionSettings) -> String? { settings.speed.map { "\(number($0, digits: 2))×" } }
    private static func loudness(_ settings: ConversionSettings) -> String? { settings.audio.loudness.map { "\(number($0).replacingOccurrences(of: "-", with: "−")) LUFS" } }

    private static func own(_ settings: ConversionSettings) -> String? { settings.ffmpegArguments.map { _ in "+ ffmpeg" } }

    // MARK: - What a name is made of

    static func place(_ place: NameTemplate.Place) -> String {
        let bundle = AppLocale.bundle
        return switch place {
        case .name: String(localized: "Name of the original", bundle: bundle)
        case .created: String(localized: "Day the original was made", bundle: bundle)
        case .date: String(localized: "Today's date", bundle: bundle)
        case .time: String(localized: "Time", bundle: bundle)
        case .preset: String(localized: "Preset", bundle: bundle)
        case .format: String(localized: "Format", bundle: bundle)
        case .codec: String(localized: "Codec", bundle: bundle)
        case .size: String(localized: "Size of the picture", bundle: bundle)
        case .number: String(localized: "Number, counted from 01", bundle: bundle)
        }
    }

    // MARK: - Why not

    static func problem(_ problem: ExtraArguments.Problem) -> String {
        let bundle = AppLocale.bundle
        return switch problem {
        case .openQuote: String(localized: "A quotation mark is never closed.", bundle: bundle)
        case .notAnOption(let word): String(localized: "“\(word)” isn't an option. Options start with a hyphen, and text with spaces needs quotation marks.", bundle: bundle)
        case .valueMissing(let option): String(localized: "\(option) needs a value after it.", bundle: bundle)
        case .optionNotAllowed(let option): String(localized: "\(option) can't be used here: it reads or writes other files, or is something FormatChef decides itself.", bundle: bundle)
        case .filterNotAllowed(let filter): String(localized: "The filter “\(filter)” can't be used here: it can reach other files, or isn't in FormatChef's ffmpeg.", bundle: bundle)
        }
    }

    static func reason(_ failure: ConversionFailure) -> String {
        let bundle = AppLocale.bundle
        return switch failure {
        case .cancelled: String(localized: "Stopped.", bundle: bundle)
        case .unreadable: String(localized: "This file can't be read. It may be damaged, or not a video, sound or picture.", bundle: bundle)
        case .picture(let name): String(localized: "\(name) can't be read. Take it out of the folder or replace it, then try again.", bundle: bundle)
        case .frames(let written, let expected): String(localized: "The video came out with \(written) frames instead of \(expected), so it was thrown away. Try again.", bundle: bundle)
        case .noFrames: String(localized: "There is no frame in what was chosen of this film.", bundle: bundle)
        case .needsConfirmation: String(localized: "This would write a great many pictures. Look at how many, then start it yourself.", bundle: bundle)
        case .noRoom(let needed, let free): String(localized: "The pictures need about \(size(needed)), and only \(size(free)) are free.", bundle: bundle)
        case .pointsAtOtherFiles: String(localized: "This is only a list that points at other files. Add those files instead.", bundle: bundle)
        case .sourceMissing: String(localized: "The original is no longer where it was.", bundle: bundle)
        case .noVideo: String(localized: "There is no picture in this file.", bundle: bundle)
        case .noAudio: String(localized: "There is no sound in this file.", bundle: bundle)
        case .containerCannotHold(let codec, let format): String(localized: "\(format.name) can't hold \(Self.codec(codec)) as it is. Choose another format or codec.", bundle: bundle)
        case .cannotReachSize(let bytes): String(localized: "It doesn't get under \(size(bytes)). Cut it shorter, or leave out the sound.", bundle: bundle)
        case .diskFull: String(localized: "The disk filled up before it was finished. Make some room, then try again.", bundle: bundle)
        case .cannotWrite(let folder): String(localized: "Nothing can be written in “\((folder as NSString).lastPathComponent)”. Choose another folder below.", bundle: bundle)
        case .arguments(let problem): String(localized: "Your arguments for ffmpeg: \(Self.problem(problem))", bundle: bundle)
        case .encoder(let message): String(localized: "The encoder gave up: \(message)", bundle: bundle)
        case .toolMissing: String(localized: "A part of FormatChef is missing. Install it again.", bundle: bundle)
        }
    }

    static func breaksOff(at seconds: Double) -> String {
        String(localized: "The original is damaged and could only be read up to \(Timecode.text(seconds, isRough: true)). The new file ends there.", bundle: AppLocale.bundle)
    }

    static var damagedPicture: String {
        String(localized: "The original is damaged. What is missing or wrong in it is so in the new file too.", bundle: AppLocale.bundle)
    }

    /// Why a file can't become what is chosen for it.
    static func misfit(_ job: ConversionJob) -> String {
        let bundle = AppLocale.bundle, name = job.settings.format.name
        if job.options.parts != nil, job.settings.format.family == .video, job.info?.video != nil {
            return String(localized: "Parts that are put together have to be encoded. Choose another codec than As it is.", bundle: bundle)
        }
        if job.isJoined, job.settings.format.family == .video, job.info?.video != nil {
            return String(localized: "Joined files have to be encoded. Choose another codec than As it is.", bundle: bundle)
        }
        return switch job.settings.format.family {
        case .audio: String(localized: "There is no sound in this file to make \(name) from.", bundle: bundle)
        case .image: String(localized: "Only pictures can become \(name). Choose another preset.", bundle: bundle)
        default: String(localized: "There is no moving picture in this file to make \(name) from.", bundle: bundle)
        }
    }
}

private extension MediaInfo {
    /// "MP3 · MP3" says it twice.
    func formatIs(_ codec: String, _ file: URL) -> Bool { file.pathExtension.lowercased() == codec }
}

extension OutputFormat {
    var isLossless: Bool { [.alac, .flac, .wav, .aiff, .png, .tiff].contains(self) }
}

extension Preset {
    /// The built-in ones are translated, the user's own are their words.
    @MainActor
    var title: String { isBuiltIn ? String(localized: String.LocalizationValue(name), bundle: AppLocale.bundle) : name }

    var systemImage: String {
        switch id {
        case "plays-everywhere": "play"
        case "smaller": "arrow.down.right.and.arrow.up.left"
        case "smallest": "arrow.down.to.line"
        case "older-devices": "tv"
        case "editing": "film"
        case "jpeg-xl-lossless": "archivebox"
        case "web", "web-image": "globe"
        case "container-only": "shippingbox"
        case _ where id.hasPrefix("under-"): "scalemass"
        default:
            switch settings.format.family { case .video: "film"; case .audio: "music.note"; case .animation: "square.stack.3d.down.right"; case .image: "photo" }
        }
    }
}
