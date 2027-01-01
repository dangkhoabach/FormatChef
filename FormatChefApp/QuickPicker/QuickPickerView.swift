import FormatChefCore
import SwiftUI

struct QuickPickerView: View {
    static let width: CGFloat = 372

    let picker: QuickPicker
    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue

    var body: some View {
        QuickPickerContent(picker: picker)
            .id(languageRaw)
            .environment(\.locale, (AppLocale(rawValue: languageRaw) ?? .systemDefault).locale)
            .themed()
            .frame(width: Self.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { picker.fit(height: $0) }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Theme.sidebar)
    }
}

private struct QuickPickerContent: View {
    let picker: QuickPicker
    private let settings = SettingsStore.shared

    var body: some View {
        VStack(spacing: 0) {
            header.padding(EdgeInsets(top: 14, leading: 14, bottom: 12, trailing: 10))
            Group {
                switch picker.phase {
                case .reading: waiting
                case .choosing(let offer): choices(offer)
                case .useless(let failure): message(Words.reason(failure), in: Theme.danger)
                case .converting: QuickProgress(picker: picker)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            if picker.phase != .converting {
                Divider()
                footer
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - What the files are

    private var header: some View {
        HStack(spacing: 11) {
            if let file = picker.files.first { QuickPicture(file: file, info: picker.infos[file], count: picker.files.count) }
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if picker.files.count == 1 { Text(verbatim: picker.files[0].lastPathComponent) } else { Text("\(picker.files.count) files") }
                }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Text(verbatim: details).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button { picker.close() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help("Close")
            .accessibilityLabel("Close")
        }
    }

    private var details: String {
        guard picker.files.count == 1 else { return picker.files.map(\.lastPathComponent).prefix(4).joined(separator: ", ") }
        guard let info = picker.infos[picker.files[0]] else { return " " }
        return Words.summary(info, of: picker.files[0])
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 12) {
            SkeletonBlock(height: 30)
            ForEach(0..<3, id: \.self) { _ in SkeletonBlock(height: 24) }
        }
        .skeleton()
    }

    private func message(_ text: String, in color: Color) -> some View {
        Text(verbatim: text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - What they can become

    private func choices(_ offer: QuickOffer) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(spacing: 5) {
                let usual = MediaKind.allCases.compactMap { offer.usual[$0] }
                MainButton(usual.count == 1 ? "\(usual[0].title)" : "Each as usual", fillsWidth: true) { picker.choose(nil) }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .help("The preset new files of this kind get. Return does the same.")
                Text(verbatim: usual.count == 1 ? usual[0].summary : usual.map(\.shortTitle).joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 9) {
                if let together = offer.together {
                    row("Together") { QuickChip(title: Text(together == .film ? "One video" : "Video with the picture")) { picker.choose(together) } }
                }
                ForEach(offer.rows) { line in
                    row(line.title) {
                        ForEach(line.presets) { preset in
                            QuickChip(title: Text(verbatim: preset.shortTitle)) { picker.choose(preset) }
                                .help(Text(verbatim: preset.title + "\n" + Words.summary(preset.settings)))
                                .accessibilityLabel(Text(verbatim: preset.title))
                        }
                        if !line.more.isEmpty { more(line) }
                    }
                }
            }
            if picker.infos.count < picker.files.count {
                message(String(localized: "\(picker.files.count - picker.infos.count) of these can't be read.", bundle: AppLocale.bundle), in: Theme.warning)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder chips: () -> some View) -> some View {
        GridRow {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).frame(height: 25).gridColumnAlignment(.leading)
            FlowLayout(spacing: 5) { chips() }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private func more(_ line: QuickOffer.Row) -> some View {
        Menu {
            ForEach(line.more) { preset in Button { picker.choose(preset) } label: { Label { Text(verbatim: preset.title) } icon: { Image(systemName: preset.systemImage) } } }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 29, height: 25)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Image(systemName: "folder").accessibilityHidden(true)
            if let folder = settings.folder { Text(verbatim: folder.lastPathComponent).lineLimit(1).truncationMode(.middle) } else { Text("Next to the original") }
            Spacer(minLength: 8)
            Button("More settings…") { picker.openWindow() }.linkButton().fixedSize()
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 14)
        .frame(height: 38)
    }
}

/// How far it is, and then what came of it.
private struct QuickProgress: View {
    let picker: QuickPicker
    @State private var isHovered = false

    var body: some View {
        let queue = QueueController.shared.queue
        VStack(alignment: .leading, spacing: 10) {
            if !picker.hasEnded {
                Capsule().fill(Theme.track).frame(height: 9)
                    .overlay(alignment: .leading) { GeometryReader { room in Capsule().fill(Theme.accent).frame(width: max(9, room.size.width * picker.fraction)) } }
                    .accessibilityElement()
                    .accessibilityLabel("Progress")
                    .accessibilityValue(Text(verbatim: Words.percent(picker.fraction)))
                HStack(spacing: 8) {
                    if queue.isPaused {
                        Text("FormatChef is paused").foregroundStyle(Theme.warning)
                        Spacer()
                        Button("Go on") { QueueController.shared.togglePause() }.sideButton()
                    } else {
                        Text(verbatim: Words.percent(picker.fraction)).fontWeight(.semibold).foregroundStyle(Theme.text)
                        if picker.jobs.count == 1, let left = picker.jobs[0].progress.secondsLeft { Text("\(Words.duration(left)) left").foregroundStyle(Theme.secondaryText) }
                        Spacer()
                        Button("Stop") { picker.stop() }.sideButton()
                    }
                }
                .monospacedDigit()
            } else {
                outcome
            }
        }
        .font(.system(size: 12.5))
        .onHover { isHovered = $0 }
        // What went well needs no click to go away.
        .task(id: "\(picker.hasEnded) \(isHovered)") {
            guard picker.hasEnded, picker.results.count == picker.jobs.count, !isHovered else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { picker.close() }
        }
    }

    @ViewBuilder
    private var outcome: some View {
        let results = picker.results, failures = picker.failures
        if !results.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Group { if results.count == 1 { Text(verbatim: results[0].file.lastPathComponent) } else { Text("\(results.count) new files") } }
                        .fontWeight(.semibold).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: weight(results)).monospacedDigit().foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 6)
                Button("Show in Finder") { picker.showInFinder() }.sideButton().fixedSize()
            }
        }
        if let first = failures.first {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
                Text(verbatim: Words.reason(first)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Show") { picker.openWindow() }.sideButton().fixedSize()
            }
        }
        if let many = picker.jobs.first(where: { $0.state == .ready && $0.needsConfirmation }) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: Words.tooMany(many)).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Look at it…") { picker.lookAtPictures() }.sideButton().fixedSize()
            }
        } else if let other = picker.jobs.first(where: { $0.state == .ready }) {
            Text(verbatim: other.lacksRoom ? Words.lacksRoom(other) : Words.misfit(other)).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
        } else if results.isEmpty, failures.isEmpty {
            Text("Stopped").foregroundStyle(Theme.secondaryText)
        }
    }

    /// "48 MB → 12 MB"
    private func weight(_ results: [ConversionResult]) -> String {
        let done = picker.jobs.filter { if case .done = $0.state { true } else { false } }
        let after = results.reduce(0) { $0 + $1.bytes }
        guard let before = done.reduce(Int64?(0), { sum, job in job.isSequence ? nil : sum.flatMap { sum in job.originalBytes.map { sum + $0 } } }) else { return Words.size(after) }
        return "\(Words.size(before)) → \(Words.size(after))"
    }
}

/// One thing the files can become.
private struct QuickChip: View {
    let title: Text
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            title.font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovered ? Theme.onAccent : Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: 25)
                .background(isHovered ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isHovered ? .clear : Theme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct QuickPicture: View {
    let file: URL
    let info: MediaInfo?
    let count: Int
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Theme.well
            if let image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: info?.isDrawing == true ? .fit : .fill)
            } else if let info {
                Image(systemName: info.kind.systemImage).font(.system(size: 17)).foregroundStyle(Theme.accentText)
            }
        }
        .frame(width: 56, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .background(alignment: .top) {
            // Several files, one behind the other.
            if count > 1 { RoundedRectangle(cornerRadius: 8).fill(Theme.accentText.opacity(0.5)).frame(width: 47, height: 20).offset(y: -3.5) }
        }
        .accessibilityHidden(true)
        .task(id: info) {
            guard let info, info.kind != .subtitles else { return image = nil }
            image = await Stills.shared.picture(of: file, info: info, height: 90)
        }
    }
}

/// One after the other, in as many lines as they need.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line + spacing, 0) }
            defer { (x, line) = (x + size.width + spacing, max(line, size.height)) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
