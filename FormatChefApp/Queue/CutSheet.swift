import FormatChefCore
import SwiftUI

/// Picks the part of a file to keep, or several, on a strip of the film itself or by typing the times.
struct CutSheet: View {
    let job: ConversionJob
    let info: MediaInfo
    @Environment(\.dismiss) private var dismiss
    @State private var cut: CutParts
    /// One new file for each part, rather than one with all of them.
    @State private var isDividing = false
    @State private var mode: TimeRangeCut.Mode
    @State private var picture: CGImage?
    @State private var strip: [CGImage?] = Array(repeating: nil, count: Self.count)
    /// Where a cut without encoding really starts; nil until it is known.
    @State private var keyFrame: Double?

    private static let count = 10

    init(job: ConversionJob, info: MediaInfo) {
        self.job = job
        self.info = info
        let cuts = job.options.parts ?? job.options.cut.map { [$0] } ?? []
        _cut = State(initialValue: CutParts(duration: info.duration ?? 0, frame: info.video.map { $0.frameRate > 0 ? 1 / $0.frameRate : 0.04 } ?? 0.1, cuts: cuts))
        _mode = State(initialValue: cuts.first?.mode ?? .exact)
    }

    private var parts: [CutParts.Part] { cut.parts }
    private var part: CutParts.Part { cut.part }
    private var chosen: Int { cut.chosen }
    private var shown: Double { cut.shown }
    private var frame: Double { cut.frame }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 16) {
                if info.video != nil { preview }
                VStack(alignment: .leading, spacing: 12) {
                    times
                    // Beside a film there is room; for a sound the line keeps its place, or the strip below would jump.
                    ZStack(alignment: .topLeading) {
                        if info.video == nil { note(Text(verbatim: " ")).hidden() }
                        explanation
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            CutStrip(cut: $cut, images: strip)
                .padding(.horizontal, 22)
                .padding(.top, 16)
            // One picture that stands still goes with one stretch of sound.
            if job.options.still == nil { tools.padding(.horizontal, 22).padding(.top, 12) }
            Spacer(minLength: 12)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Button("Whole file") { finish([]) }.sideButton()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).sideButton()
                MainButton(parts.count == 1 ? "Use this part" : isDividing ? "Make \(parts.count) files" : "Use these parts") { finish(parts) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 760, height: info.video == nil ? 436 : 508)
        .background(Theme.window)
        .task { await loadStrip() }
        .task(id: shown) { await loadPicture() }
        .task(id: "\(part.start) \(cutsFast)") { await findKeyFrame() }
    }

    /// Only a video that stays a video can go without encoding, and only when nothing is put together.
    private var canBeFast: Bool { info.video != nil && job.settings.format.family == .video && (parts.count == 1 || isDividing) }
    private var cutsFast: Bool { canBeFast && mode == .fast }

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
        VStack(alignment: .leading, spacing: 6) {
            // There for one part too: nothing below it moves when it becomes two.
            HStack(spacing: 6) {
                Text("Part \(chosen + 1) of \(parts.count)").font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
                Spacer()
                Button { cut.choose(chosen - 1) } label: { Image(systemName: "chevron.left") }.disabled(chosen == 0).help("Part before").accessibilityLabel("Part before")
                Button { cut.choose(chosen + 1) } label: { Image(systemName: "chevron.right") }.disabled(chosen == parts.count - 1).help("Next part").accessibilityLabel("Next part")
            }
            .controlSize(.small)
            .padding(.horizontal, 13)
            VStack(spacing: 0) {
                timeRow("Start", value: part.start) { cut.set(start: $0) }
                Rectangle().fill(Theme.line).frame(height: 1)
                timeRow("End", value: part.end) { cut.set(end: $0) }
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack {
                    Text("Stays").foregroundStyle(Theme.text)
                    Spacer()
                    Text(verbatim: Timecode.text(part.duration)).fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.text)
                }
                .frame(height: 38)
            }
            .padding(.horizontal, 13)
            .card()
        }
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
        if cutsFast {
            let earlier = keyFrame.map { part.start - $0 }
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
            note(parts.count == 1 ? Text("Exact starts on the picture you choose, and encodes this part again.") : Text("Exact starts on the pictures you choose, and encodes the parts again."))
        } else if parts.count > 1, !isDividing {
            note(info.subtitles.isEmpty ? Text("The parts are put together in this order.") : Text("The parts are put together in this order. Subtitles inside the film are left out."))
        } else if parts.count > 1 {
            note(Text("Each part becomes a file of its own, with a number after its name."))
        }
    }

    private func note(_ text: Text) -> some View {
        text.font(.system(size: 12)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    /// More parts, fewer, and what becomes of them.
    private var tools: some View {
        HStack(spacing: 8) {
            Button { cut.splitHere() } label: { Label("Split here", systemImage: "scissors") }
                .disabled(!cut.canSplit)
                .help("Makes two parts of this one, at the moment shown")
            Button { cut.addPart() } label: { Label("Add a part", systemImage: "plus") }
                .disabled(!cut.canAdd)
                .help("Keeps another part, from what is left out so far")
            Button { cut.removePart() } label: { Label("Leave out", systemImage: "minus") }
                .disabled(parts.count == 1)
                .help("This part doesn't stay")
            Menu("Divide") {
                Section("Into equal parts") {
                    ForEach([2, 3, 4, 5, 10], id: \.self) { count in Button { divide(every: cut.duration / Double(count)) } label: { Text(verbatim: "\(count)") } }
                }
                Section("One file every") {
                    ForEach([30.0, 60, 300, 600, 900, 1800, 3600].filter { cut.canDivide(every: $0) }, id: \.self) { length in
                        Button { divide(every: length) } label: { Text(verbatim: Words.duration(length)) }
                    }
                }
            }
            .fixedSize()
            Spacer(minLength: 8)
            if parts.count > 1 {
                Text(verbatim: Timecode.text(parts.reduce(0) { $0 + $1.duration }, isRough: true)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text)
                    .help("What stays, all together")
                Picker("What it becomes", selection: $isDividing) {
                    Text("One file").tag(false)
                    Text("A file for each").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .controlSize(.small)
        .frame(height: 24)
    }

    // MARK: - Changing

    private func divide(every length: Double) {
        cut.divide(every: length)
        isDividing = true
    }

    private func finish(_ parts: [CutParts.Part]) {
        let controller = QueueController.shared
        defer { dismiss() }
        if isDividing, parts.count > 1 {
            return controller.divide(job.id, into: parts.map { TimeRangeCut(start: $0.start, end: $0.end, mode: cutsFast ? .fast : .exact) })
        }
        let kept = parts.isEmpty ? [] : cut.joined
        if kept.count > 1 { return controller.queue.assemble(job.id, from: kept.map { TimeRangeCut(start: $0.start, end: $0.end) }) }
        // All of it is no cut.
        let cut = kept.first.flatMap { self.cut.isWhole($0) ? nil : TimeRangeCut(start: $0.start, end: $0.end, mode: cutsFast ? .fast : .exact) }
        controller.queue.changeOptions(job.id) {
            $0.cut = cut
            $0.parts = nil
            if cut == nil { $0.partNumber = nil }
        }
    }

    // MARK: - Pictures

    private func loadStrip() async {
        guard info.video != nil else { return }
        for number in 0..<Self.count {
            let time = cut.duration * (Double(number) + 0.5) / Double(Self.count)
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
        let image = await AppPaths.tools.frames(of: job.source, info: info, at: [max(0, min(shown, cut.duration - frame * 2))], height: 450).first?.image
        if !Task.isCancelled, let image { picture = image }
    }

    private func findKeyFrame() async {
        keyFrame = nil
        guard cutsFast else { return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled, let found = try? await AppPaths.tools.keyFrame(before: part.start, in: job.source, info: info), !Task.isCancelled else { return }
        keyFrame = found
    }
}

/// The film from end to end; the parts that stay are bright, the chosen one between two handles.
private struct CutStrip: View {
    @Binding var cut: CutParts
    let images: [CGImage?]

    private static let handle: CGFloat = 12

    var body: some View {
        let duration = cut.duration, parts = cut.parts, chosen = cut.chosen, shown = cut.shown
        return VStack(spacing: 6) {
            GeometryReader { room in
                // The handles stand outside the part, so the strip leaves room for them at its ends.
                let width = room.size.width - Self.handle * 2
                let place = { (time: Double) in Self.handle + width * (duration > 0 ? time / duration : 0) }
                let part = cut.part, left = place(part.start), right = place(part.end)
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
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { cut.show(Double(($0.location.x - Self.handle) / width) * duration) })
                    .accessibilityHidden(true)
                    ForEach(0...parts.count, id: \.self) { number in
                        let from = place(number == 0 ? 0 : parts[number - 1].end), to = place(number == parts.count ? duration : parts[number].start)
                        Theme.window.opacity(0.72).frame(width: max(0, to - from)).offset(x: from).allowsHitTesting(false)
                    }
                    ForEach(parts.indices.filter { $0 != chosen }, id: \.self) { number in
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Theme.accent, lineWidth: 1.5)
                            .frame(width: max(2, place(parts[number].end) - place(parts[number].start)))
                            .offset(x: place(parts[number].start))
                            .allowsHitTesting(false)
                    }
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(Theme.accent, lineWidth: 3)
                        .frame(width: max(0, right - left) + Self.handle * 2)
                        .offset(x: left - Self.handle)
                        .allowsHitTesting(false)
                    // The moment in the large picture.
                    if shown != part.start, shown != part.end {
                        Capsule().fill(.white).frame(width: 2).shadow(color: .black.opacity(0.6), radius: 1).offset(x: place(shown) - 1).allowsHitTesting(false)
                    }
                    grip("Start", at: left - Self.handle, value: part.start, width: width) { cut.set(start: $0) }
                    grip("End", at: right, value: part.end, width: width) { cut.set(end: $0) }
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
                move(Double((drag.location.x - Self.handle) / width) * cut.duration)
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
