import Foundation

/// How loud a sound is, as ffmpeg's `loudnorm` measures it (EBU R 128).
public struct Loudness: Hashable, Sendable {
    /// LUFS of the whole.
    var integrated: Double
    /// dBTP of the highest peak.
    var truePeak: Double
    /// LU between its quiet and its loud parts.
    var range: Double
    var threshold: Double
    var offset: Double

    /// Reads what `print_format=json` writes. Nil for silence, which nothing makes louder.
    init?(lines: [String]) {
        var values: [String: Double] = [:]
        for line in lines {
            let words = line.split(separator: "\"")
            if words.count >= 4, let value = Double(words[3]) { values[String(words[1])] = value }
        }
        guard let integrated = values["input_i"], let truePeak = values["input_tp"], let range = values["input_lra"], let threshold = values["input_thresh"],
              integrated.isFinite, truePeak.isFinite, integrated > -70 else { return nil }
        self.integrated = integrated
        self.truePeak = truePeak
        self.range = range
        self.threshold = threshold
        offset = values["target_offset"] ?? 0
    }

    /// Louder or quieter as a whole, so what was quiet beside the rest stays quiet beside it. Only where a peak would go
    /// over does `loudnorm` hold it down; the range asked for is never less than there is, which would make it do so everywhere.
    func filter(to target: Double) -> String {
        "\(Self.filter(to: target, range: max(11, min(50, range.rounded(.up))))):linear=true:measured_I=\(integrated):measured_TP=\(truePeak):measured_LRA=\(max(0.1, range)):measured_thresh=\(threshold):offset=\(offset)"
    }

    private static func filter(to target: Double, range: Double = 11) -> String { "loudnorm=I=\(target):TP=-1.5:LRA=\(range)" }

    /// The run of ffmpeg that only listens.
    static func measuring(_ sound: SoundSource, for target: Double) -> [String] {
        var arguments = ["-nostdin", "-hide_banner", "-nostats"]
        if let cut = sound.cut { arguments += ["-ss", CommandPlanner.seconds(cut.start), "-t", CommandPlanner.seconds(cut.duration)] }
        let filters = [sound.channels.map { CommandPlanner.mixed(to: $0) }, filter(to: target) + ":print_format=json"].compactMap { $0 }
        return arguments + ["-protocol_whitelist", "file,pipe,fd", "-i", sound.file.path, "-map", sound.stream.map { "0:\($0)" } ?? "0:a:0", "-af", filters.joined(separator: ","), "-f", "null", "-"]
    }
}

/// A sound that has to be measured before it can be brought to a loudness: exactly what goes into the new file.
public struct SoundSource: Hashable, Sendable {
    var file: URL
    /// ffmpeg's number of the stream; nil takes the first sound.
    var stream: Int?
    var cut: TimeRangeCut?
    /// What it is mixed down to; nil when it is not.
    var channels: Int?
}
