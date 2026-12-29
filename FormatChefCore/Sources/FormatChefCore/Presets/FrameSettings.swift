import Foundation

/// Which pictures are taken out of a film.
public struct FrameSettings: Hashable, Codable, Sendable {
    public enum Mode: Hashable, Codable, Sendable {
        case every
        /// One frame in so many.
        case oneIn(Int)
        /// Below 1 for one every few seconds.
        case perSecond(Double)
        /// Only those the film keeps whole, which take no time to find.
        case keyFrames
        /// The first of each scene. From 0 to 1: how much has to change for a new one.
        case scenes(Double)
        /// The one at that second of the film.
        case moment(Double)
    }

    public var mode: Mode
    /// 16 bits a colour where the film has more than 8; PNG and TIFF only.
    public var keepsDepth: Bool?

    public init(mode: Mode = .every, keepsDepth: Bool? = nil) {
        self.mode = mode
        self.keepsDepth = keepsDepth
    }
}
