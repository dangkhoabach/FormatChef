import Foundation

/// What the original has and the new file will not, though nobody asked for that: the window says so.
public enum LeftOut: Hashable, Sendable {
    /// How many subtitle tracks, and whether an MKV would hold them.
    case subtitles(Int, fitMKV: Bool)
    /// Only the first page goes in, of so many.
    case pages(of: Int)
    /// A photo looks the same everywhere, but no longer brighter on a screen that can show it; whether another format keeps that.
    case gainMap(fitsOthers: Bool)
    /// The picture gets smaller, down to this, since the codec has no larger one.
    case size(PixelSize)
    /// The new kind of file has no place for a song's cover.
    case cover
    /// A ringtone ends after this many seconds.
    case ringtone(after: Double)
    /// The picture goes in as it is, into a kind of file that can't say it is to be shown turned: it will lie on its side.
    case turn
}

extension CommandPlanner {
    /// `info` is what the file itself is, not yet what its parts make together.
    public static func leftOut(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> [LeftOut] {
        switch settings.format.family {
        case .video: [subtitlesLeftOut(info, settings, options), smallerSize(info, settings, options), turnLeftOut(info, settings, options)].compactMap { $0 }
        case .audio: [coverLeftOut(info, settings, options), ringtone(info, settings, options)].compactMap { $0 }
        case .image where !settings.takesFrames: [info.pageCount.flatMap { [.tiff, .pdf].contains(settings.format) ? nil : .pages(of: $0) }, gainMapLeftOut(info, settings, options)].compactMap { $0 }
        default: []
        }
    }

    private static func coverLeftOut(_ info: MediaInfo, _ settings: ConversionSettings, _ options: FileOptions) -> LeftOut? {
        // A film's sound never had one.
        info.kind == .audio && (info.coverIndex != nil || !options.joined.isEmpty && options.joined[0].info.coverIndex != nil) && !settings.format.holdsCover ? .cover : nil
    }

    private static func ringtone(_ info: MediaInfo, _ settings: ConversionSettings, _ options: FileOptions) -> LeftOut? {
        guard settings.format == .m4r, let whole = options.keptDuration ?? info.duration, whole / speed(info, settings: settings, options: options) > longestRingtone + 0.1 else { return nil }
        return .ringtone(after: longestRingtone)
    }

    private static func subtitlesLeftOut(_ info: MediaInfo, _ settings: ConversionSettings, _ options: FileOptions) -> LeftOut? {
        let all = options.joined.isEmpty ? info.subtitles : options.joined.flatMap(\.info.subtitles)
        // A track can't be taken apart or joined.
        let isPutTogether = !options.joined.isEmpty || options.parts != nil
        var isUnderSize = false
        if case .targetSize = settings.video.rate { isUnderSize = !keepsVideo(info, settings: settings, options: options) }
        let left = isPutTogether ? all : all.filter { subtitleCodec(from: $0.codec, isText: $0.isText, in: settings.format, isUnderSize: isUnderSize) == nil }
        return left.isEmpty ? nil : .subtitles(left.count, fitMKV: !isPutTogether && !isUnderSize)
    }

    private static func smallerSize(_ info: MediaInfo, _ settings: ConversionSettings, _ options: FileOptions) -> LeftOut? {
        // Under a size the picture gets smaller anyway, and the settings say that.
        if case .targetSize = settings.video.rate { return nil }
        guard let video = info.video, settings.video.codec == .h264, !keepsVideo(info, settings: settings, options: options) else { return nil }
        let whole = (options.joined.isEmpty ? options.crop : nil)?.size(in: video.size) ?? video.size
        let size = filmSize(of: whole, maxShortSide: settings.video.maxShortSide, codec: .h264)
        guard size != outputSize(of: whole, maxShortSide: settings.video.maxShortSide) else { return nil }
        return .size(outputSize(of: size, maxShortSide: nil, rotation: settings.video.rotation))
    }

    private static func turnLeftOut(_ info: MediaInfo, _ settings: ConversionSettings, _ options: FileOptions) -> LeftOut? {
        info.video?.rotation ?? 0 != 0 && !settings.format.holdsTurn && keepsVideo(info, settings: settings, options: options) ? .turn : nil
    }

    private static func gainMapLeftOut(_ info: MediaInfo, _ settings: ConversionSettings, _ options: FileOptions) -> LeftOut? {
        guard let map = info.gainMap else { return nil }
        if map == .gray, GainMap.formats.contains(settings.format) { return nil }
        // A JPEG that is packed as it is keeps everything.
        let isPacked = settings.format == .jxl && settings.image.lossless == true && settings.image.keepsMetadata && settings.image.resize == .original && options.crop == nil && info.formatName == "JPEG"
        return isPacked ? nil : .gainMap(fitsOthers: map == .gray)
    }
}
