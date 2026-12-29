import Foundation

/// Which frames of a film become pictures, how many those are, and what they are called.
public enum FramesPlanner {
    /// What ffmpeg writes one picture after the other of.
    public static let formats: [OutputFormat] = [.png, .jpeg, .tiff, .webp]

    /// The parts of the film that frames are taken from, in its own order; nil for all of it.
    static func parts(_ options: FileOptions) -> [Range<Double>]? {
        guard let cuts = options.parts ?? options.cut.map({ [$0] }), !cuts.isEmpty else { return nil }
        // No frame goes out twice, even where parts lie over each other.
        return cuts.sorted { $0.start < $1.start }.reduce(into: []) { parts, cut in
            if let last = parts.last, cut.start <= last.upperBound {
                parts[parts.count - 1] = last.lowerBound..<max(last.upperBound, cut.end)
            } else {
                parts.append(cut.start..<max(cut.start, cut.end))
            }
        }
    }

    // MARK: - How many

    /// How many pictures there will be, one more or less; nil when only the film itself can tell. `inFile` is how many frames it has, if somebody counted.
    public static func count(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions, inFile: Int? = nil) -> Int? {
        guard let mode = settings.frames?.mode else { return nil }
        switch mode {
        case .every: return most(info, options: options, inFile: inFile)
        case .oneIn(let step): return most(info, options: options, inFile: inFile).map { ($0 + max(1, step) - 1) / max(1, step) }
        case .perSecond(let rate): return most(info, options: options, inFile: inFile).map { pictures($0, info, rate: rate, options: options) }
        case .moment: return 1
        case .keyFrames, .scenes: return nil
        }
    }

    /// As many as there can be: where only the film can tell, all of its frames.
    static func limit(_ info: MediaInfo, settings: ConversionSettings, options: FileOptions) -> Int? {
        count(info, settings: settings, options: options) ?? most(info, options: options)
    }

    /// All frames of the parts.
    static func most(_ info: MediaInfo, options: FileOptions, inFile: Int? = nil) -> Int? {
        guard let video = info.video else { return nil }
        guard let parts = parts(options) else { return inFile ?? info.duration.map { Int(($0 * video.frameRate).rounded()) } }
        let end = info.duration ?? .infinity
        return parts.reduce(0) { $0 + max(0, first(from: min($1.upperBound, end), video.frameRate) - first(from: $1.lowerBound, video.frameRate)) }
    }

    /// The number of the first frame at that second or later.
    private static func first(from second: Double, _ frameRate: Double) -> Int { Int((second * frameRate - 0.001).rounded(.up)) }

    private static func pictures(_ frames: Int, _ info: MediaInfo, rate: Double, options: FileOptions) -> Int {
        guard frames > 0, let video = info.video, rate < video.frameRate else { return frames }
        var start = 0.0
        if let part = parts(options)?.first { start = Double(first(from: part.lowerBound, video.frameRate)) / video.frameRate - part.lowerBound }
        let end = start + Double(frames - 1) / video.frameRate
        return number(end, rate) - number(start, rate) + 1
    }

    /// Times in a film are rounded, some to a thousandth: a frame that short of its moment counts as there.
    private static let early = 0.002
    private static func number(_ second: Double, _ rate: Double) -> Int { Int(((second + early) * rate).rounded(.down)) }

    // MARK: - Which

    /// The filters that let only the wanted frames through. The input starts where the first part does.
    static func selection(_ mode: FrameSettings.Mode, parts: [Range<Double>]?) -> [String] {
        var filters: [String] = []
        if let parts, parts.count > 1 {
            let start = parts[0].lowerBound, seconds = CommandPlanner.seconds
            filters.append("select='" + parts.map { "gte(t,\(seconds($0.lowerBound - start)))*lt(t,\(seconds($0.upperBound - start)))" }.joined(separator: "+") + "'")
            // The parts follow each other without a gap: what is counted by the second goes on from one to the next.
            let gaps = zip(parts, parts.dropFirst()).map { "gte(T,\(seconds($1.lowerBound - start)))*\(seconds($1.lowerBound - $0.upperBound))" }
            filters.append("setpts='PTS-(\(gaps.joined(separator: "+")))/TB'")
        }
        switch mode {
        case .oneIn(let step) where step > 1:
            filters.append("select='not(mod(n,\(step)))'")
        case .perSecond(let rate):
            // The first frame of each stretch of time, and never one twice: `fps` would repeat frames to fill a film up.
            let number = { (time: String) in "floor((\(time)+\(early))*\(CommandPlanner.seconds(rate)))" }
            filters.append("select='isnan(prev_selected_t)+gt(\(number("t")),\(number("prev_selected_t")))'")
        case .scenes(let change):
            filters.append("select='eq(n,0)+gt(scene,\(CommandPlanner.seconds(min(1, max(0, change)))))'")
        case .every, .oneIn, .keyFrames, .moment:
            break
        }
        return filters
    }

    /// Seconds from one picture to the next at most; nil where there is no telling.
    static func step(_ mode: FrameSettings.Mode, frameRate: Double) -> Double? {
        switch mode {
        case .every: 0
        case .oneIn(let step): Double(step) / frameRate
        case .perSecond(let rate): 1 / rate
        case .keyFrames, .scenes, .moment: nil
        }
    }

    // MARK: - Names

    static func fileName(_ number: Int, _ name: String, count: Int?, format: OutputFormat) -> String {
        String(format: String(pattern(name, count: count, format: format).dropFirst(2)), number)
    }

    /// "Film-%04d.png", as ffmpeg reads it: with as many digits as the last picture needs, and at least four.
    static func pattern(_ name: String, count: Int?, format: OutputFormat) -> String {
        let digits = max(4, String(count ?? 1_000_000 - 1).count)
        var name = name
        // 255 bytes at most, with the number and the extension.
        while name.utf8.count > 255 - digits - 6 { name.removeLast() }
        // From here, whatever the name starts with; and a `%` of its own is no number.
        return "./\(name.replacingOccurrences(of: "%", with: "%%"))-%0\(digits)d.\(format.fileExtension)"
    }
}
