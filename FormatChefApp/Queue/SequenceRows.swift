import FormatChefCore
import SwiftUI

/// Of a film made from pictures: which ones, how fast they follow each other, and what becomes of those with another shape.
struct SequenceRows: View {
    let job: ConversionJob
    let sequence: SequenceOptions
    private let queue = QueueController.shared.queue

    private var pictures: PictureSequence { sequence.pictures }
    private var settings: SequenceSettings { sequence.settings }

    private func change(_ body: (inout SequenceSettings) -> Void) {
        queue.changeOptions(job.id) { if var sequence = $0.sequence { body(&sequence.settings); $0.sequence = sequence } }
    }

    private func value<Value>(_ path: WritableKeyPath<SequenceSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: path] }, set: { new in change { $0[keyPath: path] = new } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard("Pictures") { chosen }
            SettingsCard("Speed") { SequenceSpeed(settings: settings, count: pictures.count, change: change) }
            SettingsCard("Frame") { frame }
        }
    }

    // MARK: - Which pictures

    @ViewBuilder
    private var chosen: some View {
        let span = pictures.span(settings.order)
        SettingRow("First", isFirst: true) { name(span.first) }
        SettingRow("Last") { name(span.last) }
        SettingRow("Order") {
            Picker("Order", selection: value(\.order)) {
                Text("Name").tag(SequenceSettings.Order.name)
                if pictures.byDate != nil { Text("Date taken").tag(SequenceSettings.Order.dateTaken) }
            }
        }
        let notes = notes
        if !notes.isEmpty || pictures.rawCount > 0 {
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(notes, id: \.text) { note in row(note) }
                if pictures.rawCount > 0 {
                    row(Note(icon: "photo", text: settings.usesRaw ? Words.usesRaw : Words.leavesOutRaw(pictures.rawCount)))
                    HStack {
                        Text("Use the RAW files").font(.system(size: 12.5)).foregroundStyle(Theme.text)
                        Spacer(minLength: 4)
                        Toggle("Use the RAW files", isOn: value(\.usesRaw)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }
                    .padding(.leading, 22)
                    .padding(.top, -4)
                }
            }
            .padding(.vertical, 10)
        }
    }

    private func name(_ name: String) -> some View {
        Text(verbatim: name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(Text(verbatim: name))
    }

    private struct Note {
        var icon: String
        var text: String
        var isWarning = false
    }

    private func row(_ note: Note) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: note.icon).font(.system(size: 11)).foregroundStyle(note.isWarning ? Theme.warning : Theme.secondaryText).frame(width: 14).accessibilityHidden(true)
            Text(verbatim: note.text).font(.system(size: 12)).foregroundStyle(note.isWarning ? Theme.text : Theme.secondaryText).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var notes: [Note] {
        var notes: [Note] = []
        if pictures.missing.count > 0 { notes.append(Note(icon: "exclamationmark.triangle", text: Words.missing(pictures.missing), isWarning: true)) }
        if pictures.unreadable.count > 0 { notes.append(Note(icon: "exclamationmark.triangle", text: Words.unreadable(pictures.unreadable), isWarning: true)) }
        if pictures.otherFiles > 0 { notes.append(Note(icon: "doc", text: Words.otherFiles(pictures.otherFiles))) }
        // Only where some do say it: most kinds of pictures never do.
        if pictures.byDate == nil, pictures.undated > 0, pictures.undated < pictures.count { notes.append(Note(icon: "calendar", text: Words.undated(pictures.undated))) }
        let other = sequence.ofAnotherShape
        if other.count > 0 { notes.append(Note(icon: "rotate.right", text: Words.otherShape(other.count, areUpright: other.areUpright, fills: settings.fillsFrame))) }
        return notes
    }

    // MARK: - The frame

    @ViewBuilder
    private var frame: some View {
        SettingRow("Shape", isFirst: true) {
            Picker("Shape", selection: value(\.shape)) {
                Text("Like the first picture").tag(SequenceSettings.Shape.firstPicture)
                Text(verbatim: "16:9").tag(SequenceSettings.Shape.wide)
                Text(verbatim: "9:16").tag(SequenceSettings.Shape.tall)
                Text(verbatim: "1:1").tag(SequenceSettings.Shape.square)
            }
        }
        if job.settings.format.family == .video, let info = job.info {
            SettingRow("Size") {
                FilmSizes(settings: job.settings, info: info, choice: Binding(get: { job.settings.video.maxShortSide }, set: { new in queue.change([job.id]) { $0.video.maxShortSide = new } }))
            }
        }
        if sequence.ofAnotherShape.count > 0 {
            SettingRow("Pictures of another shape") { EmptyView() }
            HStack(spacing: 8) {
                FitChoice(title: "Whole", fills: false, isChosen: !settings.fillsFrame) { change { $0.fillsFrame = false } }
                FitChoice(title: "Filled", fills: true, isChosen: settings.fillsFrame) { change { $0.fillsFrame = true } }
            }
            .padding(.bottom, 12)
        }
    }
}

/// How fast the pictures follow each other: one field, and three ways to say it.
private struct SequenceSpeed: View {
    let settings: SequenceSettings
    let count: Int
    let change: ((inout SequenceSettings) -> Void) -> Void

    private enum Way: CaseIterable { case perSecond, perPicture, length }

    private var way: Way {
        switch settings.speed { case .picturesPerSecond: .perSecond; case .secondsPerPicture: .perPicture; case .length: .length }
    }

    private var rate: Double { settings.picturesPerSecond(count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            CardTabs("Speed", selection: Binding(get: { way }, set: { turn($0) }), tabs: Way.allCases) { way in
                switch way { case .perSecond: "Per second"; case .perPicture: "Per picture"; case .length: "Length" }
            }
            HStack(spacing: 9) {
                field.id(way)
                Text(unit).font(.system(size: 12.5)).foregroundStyle(Theme.text).lineLimit(1).accessibilityHidden(true)
            }
            Text(verbatim: outcome).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The same speed, said another way.
    private func turn(_ new: Way) {
        change {
            $0.speed = switch new {
            case .perSecond: .picturesPerSecond(rate)
            case .perPicture: .secondsPerPicture(1 / rate)
            case .length: .length(Double(count) / rate)
            }
        }
    }

    @ViewBuilder
    private var field: some View {
        switch settings.speed {
        case .picturesPerSecond(let value):
            LiveField(value: value, range: 0.01...SequenceSettings.fastest, show: { Words.plain($0, digits: 2) }) { new in change { $0.speed = .picturesPerSecond(new) } }.accessibilityLabel(unit)
        case .secondsPerPicture(let value):
            LiveField(value: value, range: 1 / SequenceSettings.fastest...3600, show: { Words.plain($0, digits: 3) }) { new in change { $0.speed = .secondsPerPicture(new) } }.accessibilityLabel(unit)
        case .length(let value):
            LiveField(value: value, range: 0.1...86_400, width: 76, read: Timecode.seconds, show: { Timecode.text($0, isRough: $0 >= 10 && $0.rounded() == $0) }) { new in change { $0.speed = .length(new) } }.accessibilityLabel(unit)
        }
    }

    private var unit: LocalizedStringKey {
        switch way { case .perSecond: "pictures per second"; case .perPicture: "seconds per picture"; case .length: "long in all" }
    }

    private var outcome: String {
        let long = Words.long(Double(count) / rate), each = Words.perPicture(1 / rate), many = Words.perSecond(rate)
        switch way {
        case .perSecond: return "\(long) · \(each)"
        case .perPicture: return "\(long) · \(many)"
        case .length:
            // Faster isn't possible without leaving pictures out.
            if case .length(let wanted) = settings.speed, Double(count) / wanted > SequenceSettings.fastest { return Words.longest(Double(count) / rate) }
            return "\(many) · \(each)"
        }
    }
}

/// Evens out flicker. It takes two lines to say what it is for.
struct SmoothingRow: View {
    let job: ConversionJob

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Smooth brightness changes").font(.system(size: 12.5)).foregroundStyle(Theme.text)
                Text("For flicker between pictures. Takes a little longer.").font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            Spacer(minLength: 0)
            Toggle("Smooth brightness changes", isOn: Binding(
                get: { job.options.sequence?.settings.smoothsBrightness == true },
                set: { new in QueueController.shared.queue.changeOptions(job.id) { $0.sequence?.settings.smoothsBrightness = new } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(.vertical, 10)
    }
}

/// `ToolbarTabs` on a card, as wide as the card.
private struct CardTabs<Tab: Hashable>: View {
    private let title: LocalizedStringKey
    @Binding private var selection: Tab
    private let tabs: [Tab]
    private let name: (Tab) -> LocalizedStringKey

    init(_ title: LocalizedStringKey, selection: Binding<Tab>, tabs: [Tab], name: @escaping (Tab) -> LocalizedStringKey) {
        self.title = title
        _selection = selection
        self.tabs = tabs
        self.name = name
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                let isChosen = tab == selection
                Button { if !isChosen { selection = tab } } label: {
                    Text(name(tab))
                        .font(.system(size: 11.5, weight: isChosen ? .semibold : .regular))
                        .foregroundStyle(isChosen ? Theme.accentText : Theme.secondaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(height: 23)
                        .background(isChosen ? Theme.selection : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                if tab != tabs.last { Spacer(minLength: 0) }
            }
        }
        .padding(3)
        .background(Theme.well, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// An upright picture in a wide frame, seen whole or filling it.
private struct FitChoice: View {
    let title: LocalizedStringKey
    let fills: Bool
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                ZStack {
                    Color.black
                    Landscape().frame(width: fills ? 66 : 24, height: 37)
                }
                .frame(width: 66, height: 37)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                Text(title).font(.system(size: 12, weight: isChosen ? .semibold : .regular)).foregroundStyle(Theme.text)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(isChosen ? Theme.selection : Theme.well, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(isChosen ? Theme.accentText : Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private struct Landscape: View {
        var body: some View {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.97, green: 0.78, blue: 0.64)))
                context.fill(Path(ellipseIn: CGRect(x: size.width / 2 + 3, y: 7, width: 8, height: 8)), with: .color(Color(red: 1, green: 0.95, blue: 0.86)))
                var hills = Path()
                hills.move(to: CGPoint(x: -10, y: size.height))
                for (x, y) in [(0.3, 0.42), (0.5, 0.72), (0.72, 0.5), (1.2, 1.0)] { hills.addLine(to: CGPoint(x: (x - 0.5) * 66 + size.width / 2, y: size.height * y)) }
                context.fill(hills, with: .color(Color(red: 0.72, green: 0.44, blue: 0.45)))
            }
        }
    }
}
