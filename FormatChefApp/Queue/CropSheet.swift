import FormatChefCore
import SwiftUI

extension ConversionJob {
    /// How far the picture gets turned, clockwise in degrees.
    var turn: Int { settings.format.family == .video ? settings.video.rotation : 0 }
}

/// Picks the part of the picture to keep, by a frame over the picture itself or by typing the pixels.
struct CropSheet: View {
    let job: ConversionJob
    let info: MediaInfo
    @Environment(\.dismiss) private var dismiss
    @State private var frame: CropFrame
    @State private var shape: Shape = .free
    /// The moment of the film that is shown.
    @State private var moment: Double
    @State private var picture: CGImage?
    /// Where the frame was when it was taken hold of.
    @State private var held: CGPoint?

    /// The picture is shown the way it will be turned.
    private let turn: Int
    private let room = CGSize(width: 452, height: 340)

    private enum Shape: Hashable {
        case free, original, square, wide, tall, fourThree, portrait

        /// Nil for a shape that is told by its numbers.
        var title: LocalizedStringKey? {
            switch self { case .free: "Free"; case .original: "Like the original"; default: nil }
        }
        var ratio: CGFloat? {
            switch self {
            case .free, .original: nil
            case .square: 1
            case .wide: 16 / 9
            case .tall: 9 / 16
            case .fourThree: 4 / 3
            case .portrait: 4 / 5
            }
        }
        var name: String {
            switch self { case .square: "1 : 1"; case .wide: "16 : 9"; case .tall: "9 : 16"; case .fourThree: "4 : 3"; case .portrait: "4 : 5"; default: "" }
        }
    }

    init(job: ConversionJob, info: MediaInfo) {
        self.job = job
        self.info = info
        turn = job.turn
        let size = info.video?.size ?? info.imageSize ?? PixelSize(1, 1)
        _frame = State(initialValue: CropFrame(picture: turn % 180 == 90 ? PixelSize(size.height, size.width) : size, area: job.options.crop?.turned(by: turn)))
        let cut = job.options.cut
        _moment = State(initialValue: (cut?.start ?? 0) + (cut?.duration ?? info.duration ?? 0) * 0.1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Crop").font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.text)
                Text(verbatim: job.name).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 10) {
                    canvas
                    if info.video != nil, let duration = info.duration, duration > 0.2 { slider(duration) }
                }
                VStack(alignment: .leading, spacing: 14) {
                    shapes
                    numbers
                    Text("What is outside the frame is left out of the new file. The original keeps it.")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            Spacer(minLength: 14)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Button("Whole picture") { finish(nil) }.sideButton()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).sideButton()
                MainButton("Use this frame") { finish(frame.area) }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 760, height: info.video == nil ? 488 : 520)
        .background(Theme.window)
        .task(id: moment) { await loadPicture() }
    }

    // MARK: - The picture and the frame

    /// How large a pixel of the picture is here.
    private var scale: CGFloat { min(room.width / frame.picture.width, room.height / frame.picture.height) }

    private var canvas: some View {
        let scale = scale, size = CGSize(width: frame.picture.width * scale, height: frame.picture.height * scale)
        let part = CGRect(x: frame.rect.minX * scale, y: frame.rect.minY * scale, width: frame.rect.width * scale, height: frame.rect.height * scale)
        return ZStack(alignment: .topLeading) {
            Color.black
            if let picture { Image(decorative: picture, scale: 1, orientation: orientation).resizable().frame(width: size.width, height: size.height) }
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(part)
            }
            .fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
            thirds(part)
            Rectangle().strokeBorder(Theme.accent, lineWidth: 2).frame(width: part.width, height: part.height).offset(x: part.minX, y: part.minY).allowsHitTesting(false)
            Color.clear
                .contentShape(Rectangle())
                .frame(width: part.width, height: part.height)
                .offset(x: part.minX, y: part.minY)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("picture")).onChanged { drag in
                    let from = held ?? frame.rect.origin
                    held = from
                    frame.move(to: CGPoint(x: from.x + drag.translation.width / scale, y: from.y + drag.translation.height / scale))
                }.onEnded { _ in held = nil })
            ForEach(CropFrame.Handle.all, id: \.self) { handle in
                grip(handle, at: CGPoint(x: part.midX + part.width / 2 * handle.x, y: part.midY + part.height / 2 * handle.y))
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "picture")
        // The handles reach over the edge of the picture.
        .frame(width: room.width, height: room.height)
        .padding(6)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The frame around the part that stays")
        .accessibilityValue(Text(verbatim: Words.size(PixelSize(Int(frame.pixels.width), Int(frame.pixels.height)))))
    }

    /// Lines at a third, by which pictures are composed.
    private func thirds(_ part: CGRect) -> some View {
        Path { path in
            for third in [1.0, 2.0] {
                path.move(to: CGPoint(x: part.minX + part.width * third / 3, y: part.minY))
                path.addLine(to: CGPoint(x: part.minX + part.width * third / 3, y: part.maxY))
                path.move(to: CGPoint(x: part.minX, y: part.minY + part.height * third / 3))
                path.addLine(to: CGPoint(x: part.maxX, y: part.minY + part.height * third / 3))
            }
        }
        .stroke(.white.opacity(0.45), lineWidth: 0.75)
        .allowsHitTesting(false)
    }

    private func grip(_ handle: CropFrame.Handle, at point: CGPoint) -> some View {
        let isCorner = handle.x != 0 && handle.y != 0
        let size = isCorner ? CGSize(width: 13, height: 13) : handle.x == 0 ? CGSize(width: 24, height: 8) : CGSize(width: 8, height: 24)
        return RoundedRectangle(cornerRadius: 4)
            .fill(Theme.accent)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.onAccent.opacity(0.5)))
            .frame(width: size.width, height: size.height)
            // Easier to take hold of than it looks.
            .contentShape(Rectangle().inset(by: -6))
            .position(point)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("picture")).onChanged { drag in
                frame.drag(handle, to: CGPoint(x: drag.location.x / scale, y: drag.location.y / scale))
            })
    }

    private func slider(_ duration: Double) -> some View {
        HStack(spacing: 10) {
            Slider(value: $moment, in: 0...duration) { Text("Moment shown") }.labelsHidden().controlSize(.small)
                .accessibilityValue(Text(verbatim: Timecode.text(moment, isRough: true)))
            Text(verbatim: Timecode.text(moment, isRough: true)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondaryText)
        }
        .frame(width: room.width)
    }

    private var orientation: Image.Orientation {
        switch turn { case 90: .right; case 180: .down; case 270: .left; default: .up }
    }

    // MARK: - Beside it

    private var shapes: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Shape").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                ForEach([Shape.square, .wide, .tall, .fourThree, .portrait], id: \.self) { chip($0) }
            }
            HStack(spacing: 6) {
                chip(.free)
                chip(.original)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shape")
    }

    private func chip(_ shape: Shape) -> some View {
        let isChosen = shape == self.shape
        return Button {
            self.shape = shape
            frame.setRatio(shape == .original ? frame.picture.width / frame.picture.height : shape.ratio)
        } label: {
            Group { if let title = shape.title { Text(title) } else { Text(verbatim: shape.name) } }
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(isChosen ? Theme.onAccent : Theme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(isChosen ? Theme.accent : Theme.well, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var numbers: some View {
        let pixels = frame.pixels, wide = Int(frame.picture.width), high = Int(frame.picture.height)
        return VStack(spacing: 0) {
            number("Width", Int(pixels.width), 1...wide, isFirst: true) { frame.setWidth(CGFloat($0)) }
            number("Height", Int(pixels.height), 1...high) { frame.setHeight(CGFloat($0)) }
            number("From the left", Int(pixels.minX), 0...wide) { frame.move(to: CGPoint(x: CGFloat($0), y: frame.rect.minY)) }
            number("From the top", Int(pixels.minY), 0...high) { frame.move(to: CGPoint(x: frame.rect.minX, y: CGFloat($0))) }
        }
        .padding(.horizontal, 13)
        .card()
    }

    private func number(_ title: LocalizedStringKey, _ value: Int, _ range: ClosedRange<Int>, isFirst: Bool = false, commit: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 0) {
            if !isFirst { Rectangle().fill(Theme.line).frame(height: 1) }
            HStack {
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.text)
                Spacer()
                NumberField(value: value, range: range, unit: "px", commit: commit).accessibilityLabel(title)
            }
            .controlSize(.small)
            .frame(height: 36)
        }
    }

    // MARK: - Work

    private func finish(_ area: CropArea?) {
        QueueController.shared.queue.changeOptions(job.id) { $0.crop = area?.turned(by: 360 - turn) }
        dismiss()
    }

    private func loadPicture() async {
        guard info.video != nil, let duration = info.duration else {
            picture = await Stills.shared.still(of: job.source, info: info, height: 680)
            return
        }
        // The slider passes many moments nobody asked to see.
        if picture != nil { try? await Task.sleep(for: .milliseconds(120)) }
        guard !Task.isCancelled else { return }
        // At the very end there is no picture left.
        let image = await AppPaths.tools.frames(of: job.source, info: info, at: [max(0, min(moment, duration - 0.1))], height: 680).first?.image
        if !Task.isCancelled, let image { picture = image }
    }
}
