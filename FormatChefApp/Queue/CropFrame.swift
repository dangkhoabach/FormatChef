import CoreGraphics
import FormatChefCore

/// The frame somebody draws over a picture to say what stays of it. In pixels of the picture, from its top left corner.
struct CropFrame: Equatable {
    /// A side or a corner: -1 is left or top, 1 is right or bottom, 0 is neither.
    struct Handle: Hashable {
        let x: CGFloat
        let y: CGFloat

        static let all = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)].map { Handle(x: $0.0, y: $0.1) }
    }

    let picture: CGSize
    private(set) var rect: CGRect
    /// Width by height; nil lets both change by themselves.
    private(set) var ratio: CGFloat?

    /// Encoders refuse pictures much smaller than this.
    private static let least: CGFloat = 64

    init(picture: PixelSize, area: CropArea? = nil) {
        self.picture = CGSize(width: max(1, picture.width), height: max(1, picture.height))
        let area = area ?? CropArea(x: 0, y: 0, width: 1, height: 1)
        rect = CGRect(x: area.x * self.picture.width, y: area.y * self.picture.height, width: area.width * self.picture.width, height: area.height * self.picture.height)
    }

    /// Nil when nothing is cut off.
    var area: CropArea? {
        let rect = pixels
        guard rect != CGRect(origin: .zero, size: picture) else { return nil }
        return CropArea(x: rect.minX / picture.width, y: rect.minY / picture.height, width: rect.width / picture.width, height: rect.height / picture.height)
    }

    /// The frame on whole pixels.
    var pixels: CGRect {
        let corner = CGPoint(x: rect.minX.rounded(), y: rect.minY.rounded())
        return CGRect(x: corner.x, y: corner.y, width: min(rect.width.rounded(), picture.width - corner.x), height: min(rect.height.rounded(), picture.height - corner.y))
    }

    private var smallest: CGSize { CGSize(width: min(Self.least, picture.width), height: min(Self.least, picture.height)) }

    /// The largest frame of that shape, around the middle of the present one as far as there is room.
    mutating func setRatio(_ new: CGFloat?) {
        ratio = new
        guard let new else { return }
        let width = min(picture.width, picture.height * new), size = CGSize(width: width, height: width / new)
        rect = CGRect(origin: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), size: size)
        move(to: rect.origin)
    }

    mutating func move(to corner: CGPoint) {
        rect.origin.x = min(max(0, corner.x), picture.width - rect.width)
        rect.origin.y = min(max(0, corner.y), picture.height - rect.height)
    }

    /// The side or corner across from the handle stays where it is.
    mutating func drag(_ handle: Handle, to point: CGPoint) {
        let anchor = CGPoint(x: handle.x < 0 ? rect.maxX : handle.x > 0 ? rect.minX : rect.midX, y: handle.y < 0 ? rect.maxY : handle.y > 0 ? rect.minY : rect.midY)
        resize(
            to: CGSize(width: handle.x == 0 ? rect.width : (point.x - anchor.x) * handle.x, height: handle.y == 0 ? rect.height : (point.y - anchor.y) * handle.y),
            from: anchor, handle)
    }

    /// Typed in: the top left corner stays.
    mutating func setWidth(_ width: CGFloat) { resize(to: CGSize(width: width, height: ratio.map { width / $0 } ?? rect.height), from: rect.origin, Handle(x: 1, y: 1)) }
    mutating func setHeight(_ height: CGFloat) { resize(to: CGSize(width: ratio.map { height * $0 } ?? rect.width, height: height), from: rect.origin, Handle(x: 1, y: 1)) }

    private mutating func resize(to wanted: CGSize, from anchor: CGPoint, _ handle: Handle) {
        let room = CGSize(width: Self.room(anchor.x, handle.x, picture.width), height: Self.room(anchor.y, handle.y, picture.height))
        var size = CGSize(width: min(max(wanted.width, smallest.width), room.width), height: min(max(wanted.height, smallest.height), room.height))
        if let ratio {
            let width = handle.y == 0 ? wanted.width : handle.x == 0 ? wanted.height * ratio : max(wanted.width, wanted.height * ratio)
            size.width = min(max(width, smallest.width, smallest.height * ratio), room.width, room.height * ratio)
            size.height = size.width / ratio
        }
        rect = CGRect(
            x: handle.x < 0 ? anchor.x - size.width : handle.x > 0 ? anchor.x : anchor.x - size.width / 2,
            y: handle.y < 0 ? anchor.y - size.height : handle.y > 0 ? anchor.y : anchor.y - size.height / 2,
            width: size.width, height: size.height)
    }

    /// How far it can grow from there: to one side, or evenly to both.
    private static func room(_ anchor: CGFloat, _ side: CGFloat, _ length: CGFloat) -> CGFloat {
        side > 0 ? length - anchor : side < 0 ? anchor : 2 * min(anchor, length - anchor)
    }
}

extension CropArea {
    /// The same part of the picture once it is turned clockwise by 0, 90, 180 or 270 degrees.
    func turned(by degrees: Int) -> CropArea {
        switch (degrees % 360 + 360) % 360 {
        case 90: CropArea(x: 1 - y - height, y: x, width: height, height: width)
        case 180: CropArea(x: 1 - x - width, y: 1 - y - height, width: width, height: height)
        case 270: CropArea(x: y, y: 1 - x - width, width: height, height: width)
        default: self
        }
    }
}
