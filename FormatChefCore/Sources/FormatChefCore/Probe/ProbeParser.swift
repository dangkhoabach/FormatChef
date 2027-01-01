import Foundation

/// Turns what `ffprobe -print_format json -show_format -show_streams` prints into a `MediaInfo`.
/// Every field may be missing: ffprobe leaves out what a file doesn't say.
public enum ProbeParser {
    public static func parse(_ json: Data, fileExtension: String = "") throws -> MediaInfo {
        guard let output = try? JSONDecoder().decode(Output.self, from: json) else { throw ConversionFailure.unreadable }
        let streams = output.streams ?? []
        let isCover = { (stream: Stream) in stream.disposition?["attached_pic"] == 1 }
        let video = streams.first { $0.codec_type == "video" && !isCover($0) }.flatMap(videoStream)
        let audio = streams.filter { $0.codec_type == "audio" && $0.codec_name != nil }.map(audioStream)
        let subtitles = streams.filter { $0.codec_type == "subtitle" }.map {
            SubtitleStream(index: $0.index ?? 0, codec: $0.codec_name ?? "", language: language($0), title: $0.tags?["title"])
        }
        guard video != nil || !audio.isEmpty || subtitles.contains(where: \.isText) else { throw ConversionFailure.unreadable }

        let format = output.format
        if format?.format_name == "image2" || format?.format_name?.hasSuffix("_pipe") == true && (number(format?.duration) ?? 0) == 0 {
            // A still picture that ImageIO could not read. Either macOS doesn't know its kind, or it is damaged: ffmpeg would make something out of what is left of it.
            guard let video, stillCodecs.contains(video.codec) else { throw ConversionFailure.unreadable }
            var picture = MediaInfo(kind: .image, formatName: fileExtension.uppercased(), fileSize: format?.size.flatMap(Int64.init) ?? 0, imageSize: video.size)
            picture.needsDecoding = true
            return picture
        }
        let longest = streams.compactMap { number($0.duration) }.max()
        let duration = number(format?.duration) ?? longest
        var info = MediaInfo(
            kind: video != nil ? .video : audio.isEmpty ? .subtitles : .audio,
            formatName: formatName(format?.format_name ?? "", fileExtension: fileExtension),
            fileSize: format?.size.flatMap(Int64.init) ?? 0,
            duration: duration.flatMap { $0 > 0 ? $0 : nil },
            startTime: number(format?.start_time) ?? 0,
            video: video,
            coverIndex: streams.first { $0.codec_type == "video" && isCover($0) }?.index,
            audio: audio,
            subtitles: subtitles
        )
        info.coverSize = streams.first { $0.codec_type == "video" && isCover($0) }.flatMap(videoStream)?.size
        if video != nil { info.recording = recording(format?.tags ?? [:]) }
        return info
    }

    /// Kinds of pictures that ffmpeg reads and macOS doesn't.
    private static let stillCodecs: Set<String> = ["qoi", "pcx", "dpx", "sunrast", "xbm", "xpm", "xwd", "jpegls", "dds", "fits", "pictor"]

    /// iPhones, Android phones and cameras each have their own names for it, and an MKV has them in capitals.
    private static func recording(_ tags: [String: String]) -> Recording? {
        let tags = Dictionary(tags.map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
        let apple = "com.apple.quicktime.", android = "com.android."
        let recording = Recording(
            date: tags[apple + "creationdate"], place: tags[apple + "location.iso6709"] ?? tags["location"],
            make: tags[apple + "make"] ?? tags[android + "manufacturer"] ?? tags["make"], model: tags[apple + "model"] ?? tags[android + "model"] ?? tags["model"]
        )
        return recording == Recording() ? nil : recording
    }

    private static func videoStream(_ stream: Stream) -> VideoStream? {
        guard let codec = stream.codec_name, let width = stream.width, let height = stream.height, width > 0, height > 0 else { return nil }
        let aspect = ratio(stream.sample_aspect_ratio?.replacingOccurrences(of: ":", with: "/")) ?? 1
        let isSquare = aspect <= 0 || abs(aspect - 1) < 0.001
        var size = PixelSize(isSquare ? width : Int((Double(width) * aspect).rounded()), height)
        let turn = stream.side_data_list?.compactMap(\.rotation).first ?? 0
        // ffprobe counts counterclockwise, from -180 to 180.
        let rotation = ((Int((-turn / 90).rounded()) * 90) % 360 + 360) % 360
        if rotation % 180 == 90 { size = PixelSize(size.height, size.width) }

        // VP9 and VP8 keep what is see-through beside the picture, and only a label tells of it.
        let hasAlpha = stream.tags?.contains { $0.key.lowercased() == "alpha_mode" && $0.value == "1" } == true
        let pixelFormat = hasAlpha ? "yuva420p" : stream.pix_fmt ?? "yuv420p"
        let average = ratio(stream.avg_frame_rate) ?? 0, nominal = ratio(stream.r_frame_rate) ?? 0
        let frameRate = average > 0 ? average : nominal
        return VideoStream(
            index: stream.index ?? 0, codec: codec, size: size,
            // A file that doesn't say, or says 90000 (a clock, not a rate), is taken as 30.
            frameRate: frameRate > 0 && frameRate <= 1000 ? frameRate : 30,
            bitDepth: bitDepth(stream, pixelFormat: pixelFormat), pixelFormat: pixelFormat,
            colorTransfer: stream.color_transfer, colorSpace: stream.color_space ?? "unknown", colorRange: stream.color_range,
            isInterlaced: ["tt", "bb", "tb", "bt"].contains(stream.field_order ?? ""),
            hasSquarePixels: isSquare, rotation: rotation, bitRate: stream.bit_rate.flatMap(Int.init)
        )
    }

    private static func bitDepth(_ stream: Stream, pixelFormat: String) -> Int {
        if let bits = stream.bits_per_raw_sample.flatMap(Int.init), bits > 0 { return bits }
        for depth in [10, 12, 14, 16] where pixelFormat.contains("p\(depth)") || pixelFormat.hasPrefix("p0\(depth)") { return depth }
        return 8
    }

    private static func audioStream(_ stream: Stream) -> AudioStream {
        AudioStream(
            index: stream.index ?? 0, codec: stream.codec_name ?? "", channels: stream.channels ?? 2,
            sampleRate: stream.sample_rate.flatMap(Int.init) ?? 48_000,
            bitDepth: [stream.bits_per_raw_sample.flatMap(Int.init), stream.bits_per_sample].compactMap { $0 }.first { $0 > 0 } ?? 16,
            bitRate: stream.bit_rate.flatMap(Int.init), language: language(stream),
            title: stream.tags?["title"], layout: stream.channel_layout
        )
    }

    /// "und" is how containers say they don't know.
    private static func language(_ stream: Stream) -> String? {
        stream.tags?["language"].flatMap { $0 == "und" || $0.isEmpty ? nil : $0 }
    }

    /// ffprobe names a family ("matroska,webm", "mov,mp4,m4a,3gp,3g2,mj2"); the file's own extension says which one it is.
    private static func formatName(_ name: String, fileExtension: String) -> String {
        let names = name.split(separator: ",").map(String.init)
        let own = fileExtension.lowercased()
        if names.count > 1, names.contains(own) || ["m4v", "mkv", "mka", "m4b"].contains(own) { return own.uppercased() }
        let known = ["matroska": "MKV", "asf": "WMV", "mpegts": "TS", "mpeg": "MPEG", "mov": "MOV", "png_pipe": "PNG", "apng": "APNG"]
        let first = names.first ?? own
        return known[first] ?? first.uppercased()
    }

    static func ratio(_ text: String?) -> Double? {
        let parts = (text ?? "").split(separator: "/").compactMap { Double($0) }
        guard parts.count == 2, parts[1] != 0 else { return nil }
        return parts[0] / parts[1]
    }

    private static func number(_ text: String?) -> Double? { text.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }

    private struct Output: Decodable {
        var streams: [Stream]?
        var format: Format?
    }

    private struct Format: Decodable {
        var format_name: String?
        var duration: String?
        var start_time: String?
        var size: String?
        var tags: [String: String]?
    }

    private struct Stream: Decodable {
        var index: Int?
        var codec_type: String?
        var codec_name: String?
        var width: Int?
        var height: Int?
        var sample_aspect_ratio: String?
        var pix_fmt: String?
        var r_frame_rate: String?
        var avg_frame_rate: String?
        var color_transfer: String?
        var color_space: String?
        var color_range: String?
        var field_order: String?
        var bits_per_raw_sample: String?
        var bits_per_sample: Int?
        var bit_rate: String?
        var channels: Int?
        var channel_layout: String?
        var sample_rate: String?
        var duration: String?
        var tags: [String: String]?
        var disposition: [String: Int]?
        var side_data_list: [SideData]?
    }

    private struct SideData: Decodable {
        var rotation: Double?
    }
}
