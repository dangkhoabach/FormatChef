import FormatChefCore
import SwiftUI

/// Picks the part of a file to keep, on a strip of the film itself or by typing the times.
struct CutSheet: View {
    let job: ConversionJob
    let info: MediaInfo
    @Environment(\.dismiss) private var dismiss
    @State private var start: Double
    @State private var end: Double
    @State private var mode: TimeRangeCut.Mode
    /// The moment shown large: that of the handle last moved.
    @State private var shown: Double
    @State private var picture: CGImage?
    @State private var strip: [CGImage?] = Array(repeating: nil, count: Self.count)
    /// Where a cut without encoding really starts; nil until it is known.
    @State private var keyFrame: Double?

    private static let count = 10
    private let duration: Double
    private let frame: Double

    init(job: ConversionJob, info: MediaInfo) {
        self.job = job
        self.info = info
        duration = info.duration ?? 0
        frame = info.video.map { $0.frameRate > 0 ? 1 / $0.frameRate : 0.04 } ?? 0.1
        let cut = job.options.cut
        _start = State(initialValue: cut?.start ?? 0)
        _end = State(initialValue: cut?.end ?? duration)
        _mode = State(initialValue: cut?.mode ?? .exact)
        _shown = State(initialValue: cut?.start ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 16) {
                if info.video != nil { preview }
                VStack(alignment: .leading, spacing: 12) {
                    times
                    explanation
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            CutStrip(duration: duration, frame: frame, images: strip, start: $start, end: $end) { shown = $0 }
                .padding(.horizontal, 22)
                .padding(.top, 16)
            Spacer(minLength: 16)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Button("Whole file") { finish(nil) }.sideButton()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).sideButton()
                MainButton("Use this part") { finish(TimeRangeCut(start: start, end: end, mode: canBeFast ? mode : .exact)) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 760, height: info.video == nil ? 340 : 468)
        .background(Theme.window)
        .task { await loadStrip() }
        .task(id: shown) { await loadPicture() }
        .task(id: "\(start) \(mode)") { await findKeyFrame() }
    }

    /// Only a video that stays a video can go without encoding.
    private var canBeFast: Bool { info.video != nil && job.settings.format.family == .video }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Cut").font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.text)
                Text(verbatim: job.source.lastPathComponent).font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 16)
            if canBeFast {
                Picker("How to cut", selection: $mode) {
                    Text("Exact").tag(TimeRangeCut.Mode.exact)
                    Text("Fast, without encoding").tag(TimeRangeCut.Mode.fast)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var preview: some View {
        ZStack {
            Color.black
            if let picture { Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fit) }
        }
        .frame(width: 400, height: 225)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .bottomLeading) {
            Text(verbatim: Timecode.text(shown))
                .font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                .padding(8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("The picture at \(Timecode.text(shown))"))
    }

    private var times: some View {
        VStack(spacing: 0) {
            timeRow("Start", value: start) { set(start: $0) }
            Rectangle().fill(Theme.line).frame(height: 1)
            timeRow("End", value: end) { set(end: $0) }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Text("Stays").foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: Timecode.text(end - start)).fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.text)
            }
            .frame(height: 38)
        }
        .padding(.horizontal, 13)
        .card()
    }

    private func timeRow(_ title: LocalizedStringKey, value: Double, change: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.text)
            Spacer()
            Button { change(value - frame) } label: { Image(systemName: "chevron.left") }.help("One frame back").accessibilityLabel("One frame back")
            TimeField(seconds: value, commit: change).accessibilityLabel(title)
            Button { change(value + frame) } label: { Image(systemName: "chevron.right") }.help("One frame on").accessibilityLabel("One frame on")
        }
        .controlSize(.small)
        .frame(height: 38)
    }

    @ViewBuilder
    private var explanation: some View {
        if canBeFast, mode == .fast {
            let earlier = keyFrame.map { start - $0 }
            Label {
                if let keyFrame, let earlier, earlier > frame {
                    Text("Without encoding, a film can only start at a key frame. This one will start at \(Timecode.text(keyFrame)), \(Words.number(earlier)) s earlier.")
                } else if keyFrame != nil {
                    Text("There is a key frame right here: it will start where you want it.")
                } else {
                    Text("Without encoding, a film can only start at a key frame. Looking for the one before your start.")
                }
            } icon: { Image(systemName: (earlier ?? 1) > frame ? "exclamationmark.triangle" : "checkmark") }
                .font(.system(size: 12))
                .foregroundStyle((earlier ?? 1) > frame ? Theme.warning : Theme.good)
                .fixedSize(horizontal: false, vertical: true)
        } else if canBeFast {
            Text("Exact starts on the picture you choose, and encodes this part again.").font(.system(size: 12)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Changing

    private func set(start new: Double) {
        start = min(max(0, new), end - frame)
        shown = start
    }

    private func set(end new: Double) {
        end = max(min(duration, new), start + frame)
        shown = end
    }

    private func finish(_ cut: TimeRangeCut?) {
        // All of it is no cut.
        let isWhole = cut.map { $0.start < frame / 2 && $0.end > duration - frame / 2 } ?? true
        QueueController.shared.queue.changeOptions(job.id) { $0.cut = isWhole ? nil : cut }
        dismiss()
    }

    // MARK: - Pictures

    private func loadStrip() async {
        guard info.video != nil else { return }
        for number in 0..<Self.count {
            let time = duration * (Double(number) + 0.5) / Double(Self.count)
            let image = await AppPaths.tools.frames(of: job.source, info: info, at: [time], height: 108).first?.image
            guard !Task.isCancelled else { return }
            strip[number] = image
        }
    }

    private func loadPicture() async {
        guard info.video != nil else { return }
        // A handle being dragged passes many moments nobody asked to see.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        // At the very end there is no picture left.
        let image = await AppPaths.tools.frames(of: job.source, info: info, at: [max(0, min(shown, duration - frame * 2))], height: 450).first?.image
        if !Task.isCancelled, let image { picture = image }
    }

    private func findKeyFrame() async {
        keyFrame = nil
        guard canBeFast, mode == .fast else { return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled, let found = try? await AppPaths.tools.keyFrame(before: start, in: job.source, info: info), !Task.isCancelled else { return }
        keyFrame = found
    }
}

/// The film from end to end; the part that stays is bright, between two handles.
private struct CutStrip: View {
    let duration: Double
    let frame: Double
    let images: [CGImage?]
    @Binding var start: Double
    @Binding var end: Double
    let show: (Double) -> Void

    private static let handle: CGFloat = 12

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { room in
                // The handles stand outside the part, so the strip leaves room for them at its ends.
                let width = room.size.width - Self.handle * 2
                let left = Self.handle + width * (duration > 0 ? start / duration : 0), right = Self.handle + width * (duration > 0 ? end / duration : 1)
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 1) {
                        ForEach(images.indices, id: \.self) { number in
                            Theme.well.overlay {
                                if let image = images[number] { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill) }
                            }
                            .clipped()
                        }
                    }
                    .padding(.horizontal, Self.handle)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    Theme.window.opacity(0.72).frame(width: max(0, left - Self.handle)).offset(x: Self.handle)
                    Theme.window.opacity(0.72).frame(width: max(0, Self.handle + width - right)).offset(x: right)
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(Theme.accent, lineWidth: 3)
                        .frame(width: max(0, right - left) + Self.handle * 2)
                        .offset(x: left - Self.handle)
                        .allowsHitTesting(false)
                    grip("Start", at: left - Self.handle, value: start, width: width) { start = min(max(0, $0), end - frame); show(start) }
                    grip("End", at: right, value: end, width: width) { end = max(min(duration, $0), start + frame); show(end) }
                }
                .coordinateSpace(name: "strip")
            }
            .frame(height: 54)
            HStack {
                ForEach(0..<5) { mark in
                    if mark > 0 { Spacer() }
                    Text(verbatim: Timecode.text(duration * Double(mark) / 4, isRough: true))
                }
            }
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, Self.handle)
            .accessibilityHidden(true)
        }
    }

    private func grip(_ title: LocalizedStringKey, at x: CGFloat, value: Double, width: CGFloat, move: @escaping (Double) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Theme.accent)
            .overlay { Capsule().fill(Theme.onAccent.opacity(0.55)).frame(width: 2, height: 18) }
            .frame(width: Self.handle)
            // Easier to take hold of than it looks.
            .contentShape(Rectangle().inset(by: -5))
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { drag in
                move(Double((drag.location.x - Self.handle) / width) * duration)
            })
            .pointerStyle(.columnResizeIfThere)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue(Text(verbatim: Timecode.text(value)))
            .accessibilityAdjustableAction { move(value + ($0 == .increment ? 1 : -1)) }
    }
}

private enum ColumnPointer { case columnResizeIfThere }

private extension View {
    @ViewBuilder
    func pointerStyle(_ pointer: ColumnPointer) -> some View {
        if #available(macOS 15, *) { pointerStyle(.columnResize) } else { self }
    }
}

/// A time typed in, as `1:12.4` or in seconds.
private struct TimeField: View {
    let seconds: Double
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .font(.system(size: 12.5, design: .monospaced))
            .frame(width: 96)
            .focused($isFocused)
            .onSubmit(take)
            .onChange(of: isFocused) { _, isFocused in if !isFocused { take() } }
            .onAppear { text = Timecode.text(seconds) }
            .onChange(of: seconds) { _, new in text = Timecode.text(new) }
    }

    private func take() {
        if let new = Timecode.seconds(text), text != Timecode.text(seconds) { commit(new) }
        text = Timecode.text(seconds)
    }
}
