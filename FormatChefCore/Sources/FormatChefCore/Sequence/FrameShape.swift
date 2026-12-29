import Foundation

/// The frames ffmpeg is given for a film made of pictures: every picture comes as one of them.
public struct FrameShape: Hashable, Sendable {
    public enum Pixels: String, Sendable {
        /// As video has them, BT.709: half the work for ffmpeg, but without transparency and with colours at half the size.
        case nv12
        /// sRGB, transparency not multiplied in.
        case bgra
    }

    public var size: PixelSize
    public var pixels: Pixels
    /// What is see-through stays so, bars included; otherwise pictures lie on white, and bars are black.
    public var keepsAlpha = false
    /// Pictures of another shape fill the frame and lose their edges.
    public var fills = false

    var bytes: Int { pixels == .nv12 ? size.pixels * 3 / 2 : size.pixels * 4 }
}

/// Where a picture lies in the frame: in the middle, and never enlarged.
struct Placement: Equatable {
    /// Of the whole picture as it is drawn; larger than the frame where edges are cut off.
    var size: PixelSize
    /// Of its top left corner, below 0 where edges are cut off.
    var x: Int
    var y: Int
    /// What is seen of it, in the frame.
    var visible: Area

    struct Area: Equatable {
        var x: Int
        var y: Int
        var size: PixelSize
    }

    init(_ picture: PixelSize, in shape: FrameShape) {
        let frame = shape.size, across = Double(frame.width) / Double(picture.width), down = Double(frame.height) / Double(picture.height)
        let scale = min(1, shape.fills ? max(across, down) : min(across, down))
        // Colours at half the size need even places. Rounding must not leave a line of black beside a picture that fits.
        let step = shape.pixels == .nv12 ? 2 : 1
        func side(_ length: Int, _ room: Int) -> Int {
            let side = max(step, Int((Double(length) * scale / Double(step)).rounded()) * step)
            return abs(side - room) <= 2 ? room : side
        }
        size = PixelSize(side(picture.width, frame.width), side(picture.height, frame.height))
        x = (frame.width - size.width) / 2 / step * step
        y = (frame.height - size.height) / 2 / step * step
        visible = Area(x: max(0, x), y: max(0, y), size: PixelSize(min(size.width, frame.width), min(size.height, frame.height)))
    }
}
