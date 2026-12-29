import Foundation

/// How many pictures become one film.
public struct SequenceSettings: Hashable, Codable, Sendable {
    /// Three ways to say the same.
    public enum Speed: Hashable, Codable, Sendable {
        case picturesPerSecond(Double)
        case secondsPerPicture(Double)
        /// Seconds the whole film takes.
        case length(Double)
    }

    public enum Order: String, Codable, Sendable, CaseIterable {
        case name, dateTaken
    }

    /// Of the film; that of the first picture unless another is chosen.
    public enum Shape: String, Codable, Sendable, CaseIterable {
        case firstPicture, wide, tall, square
    }

    /// Pictures a second at most. No picture is ever left out, so a film can't get shorter than this allows.
    public static let fastest = 60.0

    public var speed = Speed.picturesPerSecond(30)
    public var order = Order.name
    public var shape = Shape.firstPicture
    /// Pictures of another shape fill the frame and lose their edges; otherwise they are seen whole, with bars.
    public var fillsFrame = false
    /// Evens out the brightness from picture to picture.
    public var smoothsBrightness = false
    /// Takes the raw file where a picture has one beside it.
    public var usesRaw = false

    public init() {}

    public func picturesPerSecond(_ count: Int) -> Double {
        let wanted = switch speed {
        case .picturesPerSecond(let rate): rate
        case .secondsPerPicture(let seconds): 1 / max(seconds, .leastNonzeroMagnitude)
        case .length(let seconds): Double(count) / max(seconds, .leastNonzeroMagnitude)
        }
        return min(Self.fastest, max(wanted, .leastNonzeroMagnitude))
    }

    public func duration(_ count: Int) -> Double { Double(count) / picturesPerSecond(count) }
}

/// The pictures and what is chosen for them.
public struct SequenceOptions: Hashable, Codable, Sendable {
    public var pictures: PictureSequence
    public var settings: SequenceSettings

    public init(pictures: PictureSequence, settings: SequenceSettings = SequenceSettings()) {
        self.pictures = pictures
        self.settings = settings
    }
}

extension SequenceOptions {
    /// Of the film before a preset makes it smaller: as large as the shape fits into the first picture, so that nothing is enlarged.
    public var frameSize: PixelSize {
        let span = pictures.span(settings.order)
        let first = settings.usesRaw ? span.rawSize ?? span.size : span.size
        let ratio: Double? = switch settings.shape {
        case .firstPicture: nil
        case .wide: 16.0 / 9
        case .tall: 9.0 / 16
        case .square: 1
        }
        guard let ratio else { return first }
        let width = min(Double(first.width), Double(first.height) * ratio)
        return PixelSize(max(1, Int(width.rounded())), max(1, Int((width / ratio).rounded())))
    }

    /// How many pictures don't have the shape of the frame, and whether those stand upright in one that lies.
    public var ofAnotherShape: (count: Int, areUpright: Bool) {
        let frame = Int((Double(frameSize.width) / Double(frameSize.height) * 100).rounded())
        // A hundredth more or less is a line of pixels.
        let others = pictures.shapes.filter { abs($0.key - frame) > 1 }
        return (others.values.reduce(0, +), frame >= 100 && others.keys.allSatisfy { $0 < 100 })
    }
}
