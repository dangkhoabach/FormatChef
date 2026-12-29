import Foundation

/// Many pictures that become one film: what there is to say about them. Which files they are stands in a `SequenceList` of its own,
/// so that ten thousand of them don't make the saved queue any larger.
public struct PictureSequence: Hashable, Codable, Sendable {
    /// Where the pictures begin and end in one of the two orders.
    public struct Span: Hashable, Codable, Sendable {
        public var first: String
        public var last: String
        /// Of the first picture, upright.
        public var size: PixelSize
        /// Of the raw file that belongs to the first picture.
        public var rawSize: PixelSize?
    }

    /// How many there are, and the first few of them by name.
    public struct Names: Hashable, Codable, Sendable {
        public static let shown = 10
        public var count = 0
        public var first: [String] = []

        mutating func add(_ name: String) {
            count += 1
            if first.count < Self.shown { first.append(name) }
        }
    }

    /// Of its `SequenceList`.
    public var id: UUID
    /// The folder that was chosen, or the first of the files.
    public var source: URL
    /// The first picture that can be read, to show for all of them.
    public var cover: URL
    /// What the film is called.
    public var name: String
    public var count: Int
    public var bytes: Int64
    /// With the raw files in place of those they belong to.
    public var rawBytes: Int64
    public var byName: Span
    /// Nil when some of them don't say when they were taken: the order stays that of the names then.
    public var byDate: Span?
    /// How many don't say when they were taken.
    public var undated: Int
    /// How many pictures there are of each shape: the width in hundredths of the height.
    public var shapes: [Int: Int]
    /// The numbers left out of numbered names.
    public var missing: Names
    /// Pictures macOS can't make sense of.
    public var unreadable: Names
    /// Pictures there is a raw file of the same name for.
    public var rawCount: Int
    /// Files that are no pictures.
    public var otherFiles: Int

    public func span(_ order: SequenceSettings.Order) -> Span { order == .dateTaken ? byDate ?? byName : byName }
}
