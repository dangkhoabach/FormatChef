import FormatChefCore
import Foundation

/// The parts of a file that stay, while they are being chosen. They never overlap, and are always in the order of the film.
struct CutParts: Equatable {
    struct Part: Equatable {
        var start: Double
        var end: Double
        var duration: Double { end - start }
    }

    /// More files than this at once are a slip of the hand.
    static let most = 200

    let duration: Double
    /// Seconds one picture is on: the shortest a part can be.
    let frame: Double
    private(set) var parts: [Part]
    /// The one with the handles, by its place.
    private(set) var chosen = 0
    /// The moment shown large: that of the handle last moved, or where the strip was clicked.
    private(set) var shown: Double

    init(duration: Double, frame: Double, cuts: [TimeRangeCut] = []) {
        self.duration = duration
        self.frame = frame
        parts = cuts.isEmpty ? [Part(start: 0, end: duration)] : cuts.map { Part(start: $0.start, end: $0.end) }
        shown = parts[0].start
    }

    var part: Part { parts[chosen] }

    /// Parts that touch are one.
    var joined: [Part] {
        parts.reduce(into: []) { joined, part in
            if let last = joined.last, part.start - last.end < frame / 2 { joined[joined.count - 1].end = part.end } else { joined.append(part) }
        }
    }

    func isWhole(_ part: Part) -> Bool { part.start < frame / 2 && part.end > duration - frame / 2 }

    // MARK: - The chosen part

    /// Not into the part before, and not past its own end.
    mutating func set(start new: Double) {
        let least = chosen > 0 ? parts[chosen - 1].end : 0
        parts[chosen].start = max(least, min(new, part.end - frame))
        shown = part.start
    }

    mutating func set(end new: Double) {
        let most = chosen < parts.count - 1 ? parts[chosen + 1].start : duration
        parts[chosen].end = min(most, max(new, part.start + frame))
        shown = part.end
    }

    mutating func choose(_ new: Int) {
        chosen = min(max(new, 0), parts.count - 1)
        shown = part.start
    }

    /// Goes to that moment, and to the part it is in.
    mutating func show(_ time: Double) {
        shown = min(max(0, time), duration)
        if let under = parts.firstIndex(where: { $0.start <= shown && shown <= $0.end }) { chosen = under }
    }

    // MARK: - More and fewer

    private var partToSplit: Int? { parts.firstIndex { $0.start + frame <= shown && shown <= $0.end - frame } }
    var canSplit: Bool { partToSplit != nil && parts.count < Self.most }

    /// Two parts of the one that is shown.
    mutating func splitHere() {
        guard canSplit, let number = partToSplit else { return }
        let end = parts[number].end
        parts[number].end = shown
        parts.insert(Part(start: shown, end: end), at: number + 1)
        chosen = number + 1
    }

    /// What is left out, where there is room for a part.
    private var gaps: [Part] {
        let least = max(frame * 4, duration / 500)
        let between = (0...parts.count).map { number -> Part in
            Part(start: number == 0 ? 0 : parts[number - 1].end, end: number == parts.count ? duration : parts[number].start)
        }
        return between.filter { $0.duration >= least }
    }

    var canAdd: Bool { !gaps.isEmpty && parts.count < Self.most }

    /// Where the film is shown now if that is left out, else in the largest gap: the middle of it, to be moved from there.
    mutating func addPart() {
        guard canAdd, let gap = gaps.first(where: { $0.start < shown && shown < $0.end }) ?? gaps.max(by: { $0.duration < $1.duration }) else { return }
        let new = Part(start: gap.start + gap.duration / 4, end: gap.end - gap.duration / 4)
        chosen = parts.count { $0.start < new.start }
        parts.insert(new, at: chosen)
        shown = new.start
    }

    mutating func removePart() {
        guard parts.count > 1 else { return }
        parts.remove(at: chosen)
        choose(chosen - 1)
    }

    func canDivide(every length: Double) -> Bool { length < duration && duration / length <= Double(Self.most) }

    /// All of the file in parts of that length; the last has the rest.
    mutating func divide(every length: Double) {
        guard canDivide(every: length) else { return }
        // A rest shorter than a picture belongs to the part before it.
        let count = max(1, Int(((duration - frame) / length).rounded(.up)))
        parts = (0..<count).map { Part(start: Double($0) * length, end: $0 == count - 1 ? duration : Double($0 + 1) * length) }
        choose(0)
    }
}
