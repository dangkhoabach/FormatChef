import FormatChefCore
import Foundation
import SwiftUI

/// Sizes, lengths, names of formats and reasons, in the language of the app.
@MainActor
enum Words {
    private static var locale: Locale { AppLocale.selected.locale }

    /// "1.2 MB", and "205 KB" as Finder writes it.
    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale)).replacingOccurrences(of: "kB", with: "KB")
    }

    /// "2 min 10 s": how long something still takes, not to the second when it takes hours.
    static func duration(_ seconds: Double) -> String {
        let seconds = max(1, seconds)
        // Above ten minutes the seconds only flicker.
        let rounded = seconds >= 600 ? (seconds / 60).rounded(.up) * 60 : seconds.rounded(.up)
        return Duration.seconds(rounded).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale)).replacingOccurrences(of: ", ", with: " ")
    }

    /// "33.3 s", "33 min 20 s": how long a film is.
    static func length(_ seconds: Double, digits: Int = 1) -> String {
        guard seconds < 60 else {
            return Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale)).replacingOccurrences(of: ", ", with: " ")
        }
        return String(localized: "\(number(seconds, digits: digits)) s", bundle: AppLocale.bundle, locale: locale)
    }

    static func percent(_ fraction: Double) -> String {
        // Never "100%" for what is still being written.
        min(0.99, max(0, fraction)).formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down).locale(locale))
    }

    static func number(_ value: Double, digits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
    }

    /// For a field: without the points between thousands, which would be read as a fraction.
    static func plain(_ value: Double, digits: Int = 0) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...digits)).locale(locale))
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
        case 1: String(localized: "Mono", bundle: AppLocale.bundle, locale: locale)
        case 2: String(localized: "Stereo", bundle: AppLocale.bundle, locale: locale)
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
        } else if info.kind == .subtitles {
            if info.subtitles.count > 1 { parts.append(String(localized: "\(info.subtitles.count) subtitle tracks", bundle: AppLocale.bundle, locale: locale)) }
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
            return [String(localized: "Part \(number)", bundle: AppLocale.bundle, locale: locale), range(cut), summary(info, of: job.source, showsLength: false)].joined(separator: " · ")
        }
        if case .done(let result) = job.state, let count = result.pictureCount {
            return String(localized: "\(count) pictures in the folder “\(result.file.lastPathComponent)”", bundle: AppLocale.bundle, locale: locale)
        }
        if job.isActive, job.progress.stage == .converting, let count = job.pictureCount, let duration = job.isSequence ? info.duration : job.options.keptDuration ?? info.duration, duration > 0 {
            let made = String(localized: "\(Int(Double(count) * job.progress.fraction)) of \(count) pictures", bundle: AppLocale.bundle, locale: locale)
            let speed = (job.progress.speed ?? 0) * Double(count) / duration
            return speed < 0.1 ? made : made + " · " + String(localized: "\(number(speed, digits: speed < 10 ? 1 : 0)) a second", bundle: AppLocale.bundle, locale: locale)
        }
        if let sequence = job.options.sequence {
            return [pictures(sequence.pictures.count), size(sequence.pictures.span(sequence.settings.order).size), info.duration.map { length($0) }].compactMap { $0 }.joined(separator: " · ")
        }
        if let still = job.options.still {
            return [job.source.pathExtension.uppercased(), still.file?.lastPathComponent ?? String(localized: "its own cover", bundle: AppLocale.bundle, locale: locale), size(still.size), info.duration.map { Timecode.text($0, isRough: true) }]
                .compactMap { $0 }.joined(separator: " · ")
        }
        guard job.isJoined else { return summary(info, of: job.source) }
        let together = info.duration.map { Timecode.text($0, isRough: true) }
        return [String(localized: "\(job.options.joined.count) files, joined", bundle: AppLocale.bundle, locale: locale), info.video.map { size($0.size) }, together].compactMap { $0 }.joined(separator: " · ")
    }

    static func pictures(_ count: Int) -> String { String(localized: "\(count) pictures", bundle: AppLocale.bundle, locale: locale) }

    /// "60 pictures, about 34 MB"
    static func pictures(_ count: Int, _ bytes: Int64?) -> String {
        guard let bytes else { return pictures(count) }
        return String(localized: "\(count) pictures, about \(size(bytes))", bundle: AppLocale.bundle, locale: locale)
    }

    /// What will come of the files that are ready, when there is something to say about all of them together.
    static func plan(_ sum: QueueSum) -> String? {
        let bundle = AppLocale.bundle
        if sum.films + sum.takenFrom == 0 {
            guard sum.ready > 1, let format = sum.format else { return nil }
            return String(localized: "\(format.name) for each of them", bundle: bundle, locale: locale)
        }
        guard sum.films + sum.takenFrom == sum.ready else { return nil }
        var parts: [String] = []
        let shown = sum.filmPictures
        if sum.films == 1 { parts.append(String(localized: "One video from \(shown) pictures", bundle: bundle, locale: locale)) }
        if sum.films > 1 { parts.append(String(localized: "\(sum.films) videos from \(shown) pictures", bundle: bundle, locale: locale)) }
        if sum.takenFrom > 0 {
            // Of scenes nobody knows beforehand.
            let part = switch (sum.takenPictures, sum.takenFrom) {
            case (let count?, 1): String(localized: "\(count) pictures from one video", bundle: bundle, locale: locale)
            case (let count?, let videos): String(localized: "\(count) pictures from \(videos) videos", bundle: bundle, locale: locale)
            case (nil, 1): String(localized: "pictures from one video", bundle: bundle, locale: locale)
            case (nil, let videos): String(localized: "pictures from \(videos) videos", bundle: bundle, locale: locale)
            }
            parts.append(part)
        }
        let sentence = parts.count == 2 ? String(localized: "\(parts[0]), and \(parts[1])", bundle: bundle, locale: locale) : parts[0]
        return sentence.prefix(1).uppercased(with: locale) + sentence.dropFirst()
    }

    /// "0:30 – 1:00"
    static func range(_ cut: TimeRangeCut) -> String { "\(Timecode.text(cut.start, isRough: true)) – \(Timecode.text(cut.end, isRough: true))" }

    static func track(_ track: AudioStream, number: Int) -> String {
        let language = track.language.flatMap { $0 == "und" ? nil : locale.localizedString(forLanguageCode: $0) }
        return (["\(number)", track.title, language, codec(track.codec), channels(track.channels)] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    static func track(_ track: SubtitleStream, number: Int) -> String {
        let language = track.language.flatMap { $0 == "und" ? nil : locale.localizedString(forLanguageCode: $0) }
        return (["\(number)", track.title, language] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - What there is to say about many pictures

    static func missing(_ names: PictureSequence.Names) -> String {
        String(localized: "\(names.count) pictures are missing: \(listed(names))", bundle: AppLocale.bundle, locale: locale)
    }

    static func unreadable(_ names: PictureSequence.Names) -> String {
        String(localized: "\(names.count) pictures can't be read, and the video stops at them: \(listed(names))", bundle: AppLocale.bundle, locale: locale)
    }

    /// "0050, 0051, 0120 and 42 more"
    private static func listed(_ names: PictureSequence.Names) -> String {
        let shown = names.first.joined(separator: ", "), left = names.count - names.first.count
        return left > 0 ? String(localized: "\(shown) and \(left) others", bundle: AppLocale.bundle, locale: locale) : shown
    }

    static func otherFiles(_ count: Int) -> String { String(localized: "\(count) files that are no pictures are left out", bundle: AppLocale.bundle, locale: locale) }
    static func undated(_ count: Int) -> String { String(localized: "\(count) pictures don't say when they were taken, so they can only go by name", bundle: AppLocale.bundle, locale: locale) }
    static func leavesOutRaw(_ count: Int) -> String { String(localized: "\(count) RAW files of the same name are left out", bundle: AppLocale.bundle, locale: locale) }
    static var usesRaw: String { String(localized: "The RAW files go in instead of the others. That takes longer.", bundle: AppLocale.bundle, locale: locale) }

    static func otherShape(_ count: Int, areUpright: Bool, fills: Bool) -> String {
        let bundle = AppLocale.bundle
        return switch (areUpright, fills) {
        case (true, false): String(localized: "\(count) pictures stand upright and get bars", bundle: bundle, locale: locale)
        case (true, true): String(localized: "\(count) pictures stand upright and lose their edges", bundle: bundle, locale: locale)
        case (false, false): String(localized: "\(count) pictures have another shape and get bars", bundle: bundle, locale: locale)
        case (false, true): String(localized: "\(count) pictures have another shape and lose their edges", bundle: bundle, locale: locale)
        }
    }

    static func long(_ seconds: Double) -> String { String(localized: "\(length(seconds)) long", bundle: AppLocale.bundle, locale: locale) }
    static func perPicture(_ seconds: Double) -> String { String(localized: "\(length(seconds, digits: 2)) per picture", bundle: AppLocale.bundle, locale: locale) }
    static func perSecond(_ rate: Double) -> String { String(localized: "\(number(rate, digits: 2)) pictures per second", bundle: AppLocale.bundle, locale: locale) }
    static func longest(_ seconds: Double) -> String {
        String(localized: "It gets \(length(seconds)) long: \(Int(SequenceSettings.fastest)) pictures a second is the fastest, and none is left out.", bundle: AppLocale.bundle, locale: locale)
    }

    // MARK: - What it becomes

    static func codec(_ codec: VideoCodec, keepsTransparency: Bool = false) -> String {
        switch codec {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .mpeg4: "MPEG-4"
        case .proRes: keepsTransparency ? "ProRes 4444" : "ProRes 422"
        case .copy: String(localized: "As it is", bundle: AppLocale.bundle, locale: locale)
        }
    }

    /// "MP4 · H.264 · AAC"
    static func summary(_ settings: ConversionSettings, isSequence: Bool = false) -> String {
        switch settings.format.family {
        case .video:
            if settings.video.codec == .copy { return settings.format.name + " · " + String(localized: "nothing encoded", bundle: AppLocale.bundle, locale: locale) }
            var parts = [settings.format.name, codec(settings.video.codec, keepsTransparency: settings.video.keepsTransparency == true)]
            if let side = settings.video.maxShortSide { parts.append("\(side)p") }
            parts.append(settings.format == .webm ? "Opus" : settings.format == .avi ? "MP3" : settings.video.codec == .proRes ? "PCM" : "AAC")
            return (parts + [loudness(settings), speed(settings), own(settings)].compactMap { $0 }).joined(separator: " · ")
        case .audio:
            if settings.audio.keepsSound == true { return settings.format.name + " · " + String(localized: "nothing encoded", bundle: AppLocale.bundle, locale: locale) }
            return [settings.format.name, settings.audio.bitRate.flatMap { settings.format.isLossless ? nil : "\($0) kbps" }, loudness(settings), speed(settings), own(settings)]
                .compactMap { $0 }.joined(separator: " · ")
        case .animation:
            return (["\(settings.format.name)", "\(settings.animation.maxLongSide) px"] + (isSequence ? [] : ["\(number(settings.animation.frameRate)) fps"]) + [speed(settings), own(settings)].compactMap { $0 }).joined(separator: " · ")
        case .subtitles:
            return settings.format.name
        case .image:
            var parts = [settings.format.name]
            if let mode = settings.frames?.mode { parts.append(taking(mode)) }
            switch settings.image.resize {
            case .original: break
            case .longSide(let side): parts.append("\(side) px")
            case .percent(let percent): parts.append("\(percent)%")
            }
            if settings.format == .jxl, settings.image.lossless == true {
                parts.append(String(localized: "nothing lost", bundle: AppLocale.bundle, locale: locale))
            } else if let bytes = settings.image.maxBytes, !settings.takesFrames {
                parts.append(String(localized: "under \(bytes % 1_000_000 == 0 ? "\(bytes / 1_000_000) MB" : "\(bytes / 1000) KB")", bundle: AppLocale.bundle, locale: locale))
            } else if !settings.format.isLossless, !settings.takesFrames { parts.append(String(localized: "quality \(settings.image.quality)", bundle: AppLocale.bundle, locale: locale)) }
            return parts.joined(separator: " · ")
        }
    }

    private static func taking(_ mode: FrameSettings.Mode) -> String {
        let bundle = AppLocale.bundle
        return switch mode {
        case .every: String(localized: "every frame", bundle: bundle, locale: locale)
        case .oneIn(let step): String(localized: "every \(step) frames", bundle: bundle, locale: locale)
        case .perSecond(let rate) where rate < 1: String(localized: "one every \(length(1 / rate))", bundle: bundle, locale: locale)
        case .perSecond(let rate): String(localized: "\(number(rate, digits: 2)) a second", bundle: bundle, locale: locale)
        case .keyFrames: String(localized: "key frames", bundle: bundle, locale: locale)
        case .scenes: String(localized: "one of each scene", bundle: bundle, locale: locale)
        case .moment(let second): String(localized: "at \(Timecode.text(second))", bundle: bundle, locale: locale)
        }
    }

    private static func speed(_ settings: ConversionSettings) -> String? { settings.speed.map { "\(number($0, digits: 2))×" } }
    private static func loudness(_ settings: ConversionSettings) -> String? { settings.audio.loudness.map { "\(number($0).replacingOccurrences(of: "-", with: "−")) LUFS" } }

    private static func own(_ settings: ConversionSettings) -> String? { settings.ffmpegArguments.map { _ in "+ ffmpeg" } }

    // MARK: - What a name is made of

    static func place(_ place: NameTemplate.Place) -> String {
        let bundle = AppLocale.bundle
        return switch place {
        case .name: String(localized: "Name of the original", bundle: bundle, locale: locale)
        case .created: String(localized: "Day the original was made", bundle: bundle, locale: locale)
        case .date: String(localized: "Today's date", bundle: bundle, locale: locale)
        case .time: String(localized: "Time", bundle: bundle, locale: locale)
        case .preset: String(localized: "Preset", bundle: bundle, locale: locale)
        case .format: String(localized: "Format", bundle: bundle, locale: locale)
        case .codec: String(localized: "Codec", bundle: bundle, locale: locale)
        case .size: String(localized: "Size of the picture", bundle: bundle, locale: locale)
        case .number: String(localized: "Number, counted from 01", bundle: bundle, locale: locale)
        }
    }

    // MARK: - Why not

    static func problem(_ problem: ExtraArguments.Problem) -> String {
        let bundle = AppLocale.bundle
        return switch problem {
        case .openQuote: String(localized: "A quotation mark is never closed.", bundle: bundle, locale: locale)
        case .notAnOption(let word): String(localized: "“\(word)” isn't an option. Options start with a hyphen, and text with spaces needs quotation marks.", bundle: bundle, locale: locale)
        case .valueMissing(let option): String(localized: "\(option) needs a value after it.", bundle: bundle, locale: locale)
        case .optionNotAllowed(let option): String(localized: "\(option) can't be used here: it reads or writes other files, or is something FormatChef decides itself.", bundle: bundle, locale: locale)
        case .filterNotAllowed(let filter): String(localized: "The filter “\(filter)” can't be used here: it can reach other files, or isn't in FormatChef's ffmpeg.", bundle: bundle, locale: locale)
        }
    }

    static func reason(_ failure: ConversionFailure) -> String {
        let bundle = AppLocale.bundle
        return switch failure {
        case .cancelled: String(localized: "Stopped.", bundle: bundle, locale: locale)
        case .unreadable: String(localized: "This file can't be read. It may be damaged, or not a video, sound or picture.", bundle: bundle, locale: locale)
        case .picture(let name): String(localized: "\(name) can't be read. Take it out of the folder or replace it, then try again.", bundle: bundle, locale: locale)
        case .tooFewPictures(let count):
            count == 0 ? String(localized: "There is no picture here that can be read.", bundle: bundle, locale: locale) : String(localized: "A video needs at least two pictures.", bundle: bundle, locale: locale)
        case .frames(let written, let expected): String(localized: "The video came out with \(written) frames instead of \(expected), so it was thrown away. Try again.", bundle: bundle, locale: locale)
        case .noFrames: String(localized: "There is no frame in what was chosen of this film.", bundle: bundle, locale: locale)
        case .needsConfirmation: String(localized: "This would write a great many pictures. Look at how many, then start it yourself.", bundle: bundle, locale: locale)
        case .noRoom(let needed, let free): String(localized: "The pictures need about \(size(needed)), and only \(size(free)) are free.", bundle: bundle, locale: locale)
        case .pointsAtOtherFiles: String(localized: "This is only a list that points at other files. Add those files instead.", bundle: bundle, locale: locale)
        case .sourceMissing: String(localized: "The original is no longer where it was.", bundle: bundle, locale: locale)
        case .noVideo: String(localized: "There is no picture in this file.", bundle: bundle, locale: locale)
        case .noAudio: String(localized: "There is no sound in this file.", bundle: bundle, locale: locale)
        case .noSubtitles: String(localized: "There are no subtitles in this file that are text.", bundle: bundle, locale: locale)
        case .containerCannotHold(let codec, let format): String(localized: "\(format.name) can't hold \(Self.codec(codec)) as it is. Choose another format or codec.", bundle: bundle, locale: locale)
        case .cannotReachSize(let bytes): String(localized: "It doesn't get under \(size(bytes)). Cut it shorter, or leave out the sound.", bundle: bundle, locale: locale)
        case .pictureCannotReachSize(let bytes): String(localized: "It doesn't get under \(size(bytes)), however small the picture is made. Allow it more.", bundle: bundle, locale: locale)
        case .diskFull: String(localized: "The disk filled up before it was finished. Make some room, then try again.", bundle: bundle, locale: locale)
        case .cannotWrite(let folder): String(localized: "Nothing can be written in “\((folder as NSString).lastPathComponent)”. Choose another folder below.", bundle: bundle, locale: locale)
        case .arguments(let problem): String(localized: "Your arguments for ffmpeg: \(Self.problem(problem))", bundle: bundle, locale: locale)
        case .encoder(let message): String(localized: "The encoder gave up: \(message)", bundle: bundle, locale: locale)
        case .toolMissing: String(localized: "A part of FormatChef is missing. Install it again.", bundle: bundle, locale: locale)
        }
    }

    /// Why it waits for somebody, though it is ready.
    static func tooMany(_ job: ConversionJob) -> String {
        let bundle = AppLocale.bundle
        guard let count = job.frames?.files else { return reason(.needsConfirmation(files: nil, bytes: nil)) }
        let sum = pictures(count, job.frames?.bytes)
        return job.origin == .watchedFolder
            ? String(localized: "This would write \(sum). It came from a watched folder, so it waits for you.", bundle: bundle, locale: locale)
            : String(localized: "This would write \(sum). It waits until you agree.", bundle: bundle, locale: locale)
    }

    static func lacksRoom(_ job: ConversionJob) -> String {
        let bundle = AppLocale.bundle, bytes = size(job.frames?.bytes ?? 0), free = size(job.freeBytes ?? 0)
        guard let count = job.frames?.files else { return reason(.noRoom(needed: job.frames?.bytes ?? 0, free: job.freeBytes ?? 0)) }
        return String(localized: "\(count) pictures need about \(bytes). This disk has \(free) left.", bundle: bundle, locale: locale)
    }

    static func breaksOff(at seconds: Double) -> String {
        String(localized: "The original is damaged and could only be read up to \(Timecode.text(seconds, isRough: true)). The new file ends there.", bundle: AppLocale.bundle, locale: locale)
    }

    static var damagedPicture: String {
        String(localized: "The original is damaged. What is missing or wrong in it is so in the new file too.", bundle: AppLocale.bundle, locale: locale)
    }

    static func leftOut(_ part: LeftOut) -> String {
        let bundle = AppLocale.bundle
        return switch part {
        case .subtitles(let count, true): String(localized: "\(count) subtitle tracks don't go in. An MKV can hold them.", bundle: bundle, locale: locale)
        case .subtitles(let count, false): String(localized: "\(count) subtitle tracks don't go in.", bundle: bundle, locale: locale)
        case .pages(let count): String(localized: "Only the first of \(count) pages goes in. A TIFF can hold all of them.", bundle: bundle, locale: locale)
        case .gainMap(true): String(localized: "The HDR part of this photo doesn't go in. JPEG, HEIC and AVIF can hold it.", bundle: bundle, locale: locale)
        case .gainMap(false): String(localized: "The HDR part of this photo doesn't go in.", bundle: bundle, locale: locale)
        case .cover: String(localized: "The cover doesn't go in. MP3, M4A, FLAC and AIFF can hold it.", bundle: bundle, locale: locale)
        case .ringtone(let seconds): String(localized: "iPhone takes ringtones of up to \(Int(seconds)) seconds, so it ends there. Cut out the part you want.", bundle: bundle, locale: locale)
        case .turn: String(localized: "The picture will lie on its side: this kind of file can't say which way up it is. Choose another codec than As it is, and it is turned.", bundle: bundle, locale: locale)
        case .size(let size): String(localized: "The picture gets smaller, \(Self.size(size)): the Mac makes no larger one in H.264. HEVC keeps the size.", bundle: bundle, locale: locale)
        }
    }

    /// Why a file can't become what is chosen for it.
    static func misfit(_ job: ConversionJob) -> String {
        let bundle = AppLocale.bundle, name = job.settings.format.name
        if job.options.still != nil {
            return String(localized: "A picture and its sound can't become \(name) this way. Choose another preset.", bundle: bundle, locale: locale)
        }
        if job.isJoined || job.options.parts != nil, job.settings.format.family == .subtitles {
            return String(localized: "Subtitles can't be put together from several parts or files. Choose another preset.", bundle: bundle, locale: locale)
        }
        if job.isJoined, job.settings.takesFrames {
            return String(localized: "Pictures can't be taken out of joined files. Take them apart, or choose another preset.", bundle: bundle, locale: locale)
        }
        if job.options.parts != nil, job.settings.format.family == .video, job.info?.video != nil {
            return String(localized: "Parts that are put together have to be encoded. Choose another codec than As it is.", bundle: bundle, locale: locale)
        }
        if job.isJoined, job.settings.format.family == .video, job.info?.video != nil {
            return String(localized: "Joined files have to be encoded. Choose another codec than As it is.", bundle: bundle, locale: locale)
        }
        return switch job.settings.format.family {
        case .audio: String(localized: "There is no sound in this file to make \(name) from.", bundle: bundle, locale: locale)
        case .subtitles: job.info?.subtitles.isEmpty == false
            ? String(localized: "The subtitles in this file are pictures of text, which can't become \(name).", bundle: bundle, locale: locale)
            : String(localized: "There are no subtitles in this file to make \(name) from.", bundle: bundle, locale: locale)
        case .image: String(localized: "Only pictures can become \(name). Choose another preset.", bundle: bundle, locale: locale)
        default: String(localized: "There is no moving picture in this file to make \(name) from.", bundle: bundle, locale: locale)
        }
    }
}

private extension MediaInfo {
    /// "MP3 · MP3" says it twice.
    func formatIs(_ codec: String, _ file: URL) -> Bool { file.pathExtension.lowercased() == codec }
}

extension Preset {
    /// The built-in ones are translated, the user's own are their words.
    @MainActor
    var title: String { isBuiltIn ? String(localized: String.LocalizationValue(name), bundle: AppLocale.bundle) : name }

    /// "MP4 · H.264 · AAC"; the built-in ones that take pictures out of a film say in their names which.
    @MainActor
    var summary: String { settings.takesFrames && isBuiltIn ? settings.format.name : Words.summary(settings) }

    var systemImage: String {
        switch id {
        case "plays-everywhere": "play"
        case "smaller": "arrow.down.right.and.arrow.up.left"
        case "smallest": "arrow.down.to.line"
        case "older-devices": "tv"
        case "editing": "film"
        case "transparent", "transparent-web": "checkerboard.rectangle"
        case "avi": "opticaldisc"
        case "ts": "antenna.radiowaves.left.and.right"
        case "ringtone": "bell"
        case "ico", "icns": "app"
        case "pdf": "doc"
        case "jpeg-xl-lossless": "archivebox"
        case "web", "web-image": "globe"
        case "container-only": "shippingbox"
        case "every-frame": "film"
        case "picture-every-second": "clock"
        case "picture-of-each-scene": "rectangle.split.2x1"
        case _ where isUnderASize: "scalemass"
        default:
            switch settings.format.family { case .video: "film"; case .audio: "music.note"; case .animation: "square.stack.3d.down.right"; case .image: "photo"; case .subtitles: "captions.bubble" }
        }
    }
}
