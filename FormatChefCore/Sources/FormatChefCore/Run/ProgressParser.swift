import Foundation

/// Reads the blocks `ffmpeg -progress` prints: `key=value` lines, each block ended by a `progress` line.
public struct ProgressParser: Sendable {
    public struct Report: Equatable, Sendable {
        /// Seconds of the new file written so far: of the sound or the picture, whichever is further.
        public var time: Double
        /// Pictures written so far.
        public var frames: Int?
        /// Bytes written so far.
        public var bytes: Int64
        /// Times real time.
        public var speed: Double?
        public var isLast: Bool
    }

    private var values: [String: String] = [:]

    public init() {}

    /// A report when the line ends a block that says how far it is.
    public mutating func add(_ line: String) -> Report? {
        guard let equals = line.firstIndex(of: "=") else { return nil }
        let key = String(line[..<equals]), value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        guard key == "progress" else {
            values[key] = value
            return nil
        }
        defer { values = [:] }
        // `out_time_ms` counts microseconds too, whatever its name says. Both are "N/A" until the first frame is out.
        guard let microseconds = values["out_time_us"].flatMap(Double.init) else { return nil }
        return Report(
            time: max(0, microseconds / 1_000_000),
            frames: values["frame"].flatMap(Int.init),
            bytes: values["total_size"].flatMap(Int64.init) ?? 0,
            speed: values["speed"].flatMap { Double($0.replacingOccurrences(of: "x", with: "")) },
            isLast: value == "end"
        )
    }
}

/// How a conversion is getting on, for the window.
public struct ConversionProgress: Hashable, Sendable {
    public enum Stage: Hashable, Sendable {
        /// Trying a few seconds to find the size that fits; the short side being tried, nil for the original's.
        case trying(shortSide: Int?)
        /// Listening to the sound, to know how much louder it has to be.
        case measuring
        case converting
    }

    public var stage: Stage
    /// 0 to 1.
    public var fraction: Double
    public var speed: Double?
    public var secondsLeft: Double?
    /// What the new file will weigh, once enough is written to tell.
    public var expectedBytes: Int64?

    public init(stage: Stage = .converting, fraction: Double = 0, speed: Double? = nil, secondsLeft: Double? = nil, expectedBytes: Int64? = nil) {
        self.stage = stage
        self.fraction = fraction
        self.speed = speed
        self.secondsLeft = secondsLeft
        self.expectedBytes = expectedBytes
    }

    /// `frameRate` is given when the picture is encoded: the sound runs a second or two ahead of it, and the picture is what takes the time.
    init(_ report: ProgressParser.Report, duration: Double?, frameRate: Double? = nil, pace: inout Pace, now: Double) {
        var time = report.time
        if let frameRate, frameRate > 0, let frames = report.frames { time = min(time, Double(frames) / frameRate) }
        let fraction = duration.map { $0 > 0 ? min(1, time / $0) : 0 } ?? 0
        pace.add(time, at: now)
        self.init(
            fraction: report.isLast ? 1 : fraction, speed: pace.speed ?? report.speed,
            secondsLeft: report.isLast ? 0 : duration.flatMap { duration in pace.speed.map { max(0, duration - time) / $0 } },
            // The first seconds say little about the rest.
            expectedBytes: fraction >= 0.05 && report.bytes > 0 ? Int64(Double(report.bytes) / fraction) : nil
        )
    }
}

/// How fast it goes lately. ffmpeg's own number counts from the start, and the start is quicker than the rest: the encoders fill up first.
struct Pace: Sendable {
    /// Seconds looked back.
    static let window = 20.0
    private var marks: [(now: Double, time: Double)] = []

    mutating func add(_ time: Double, at now: Double) {
        guard time > 0 else { return }
        // A gap is a pause, or the Mac asleep.
        if let last = marks.last, now - last.now > 2 { marks = [] }
        marks.append((now, time))
        while marks.count > 2, now - marks[1].now >= Self.window { marks.removeFirst() }
    }

    /// Times real time; nil until there is a second to go by.
    var speed: Double? {
        guard let first = marks.first, let last = marks.last, last.now - first.now >= 1, last.time > first.time else { return nil }
        return (last.time - first.time) / (last.now - first.now)
    }
}
