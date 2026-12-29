import FormatChefCore
import SwiftUI

/// Which pictures are taken out of a film, and how many that makes.
struct FrameRows: View {
    let job: ConversionJob
    let info: MediaInfo
    let frames: FrameSettings
    let isSingle: Bool
    let change: ((inout ConversionSettings) -> Void) -> Void

    private enum Way: Hashable { case every, oneIn, perSecond, keyFrames, scenes, moment }

    private var way: Way {
        switch frames.mode { case .every: .every; case .oneIn: .oneIn; case .perSecond: .perSecond; case .keyFrames: .keyFrames; case .scenes: .scenes; case .moment: .moment }
    }

    private func take(_ mode: FrameSettings.Mode) { change { $0.frames?.mode = mode } }

    private func turn(_ new: Way) {
        let mode: FrameSettings.Mode = switch new {
        case .every: .every
        case .oneIn: .oneIn(10)
        case .perSecond: .perSecond(1)
        case .keyFrames: .keyFrames
        case .scenes: .scenes(0.3)
        // The first moments of a film are often black.
        case .moment: .moment(((job.options.cut?.start ?? 0) + min(5, (job.options.keptDuration ?? info.duration ?? 0) / 2)).rounded(.down))
        }
        take(mode)
    }

    var body: some View {
        SettingsCard("Frames") {
            SettingRow("Take", isFirst: true) {
                Picker("Take", selection: Binding(get: { way }, set: { turn($0) })) {
                    Text("Every frame").tag(Way.every)
                    Text("Every few frames").tag(Way.oneIn)
                    Text("So many a second").tag(Way.perSecond)
                    Text("Key frames only").tag(Way.keyFrames)
                    Text("One of each scene").tag(Way.scenes)
                    Divider()
                    Text("One moment").tag(Way.moment)
                }
            }
            choice
            if isSingle { sum }
        }
    }

    @ViewBuilder
    private var choice: some View {
        switch frames.mode {
        case .every:
            EmptyView()
        case .oneIn(let step):
            SettingRow("One frame in") {
                LiveField(value: Double(step), range: 2...100_000, read: { Int($0.trimmingCharacters(in: .whitespaces)).map(Double.init) }, show: { Words.plain($0) }) { take(.oneIn(Int($0))) }.accessibilityLabel("One frame in")
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            FrameRuler(step: step).padding(.top, 11)
        case .perSecond(let rate):
            SettingRow("Pictures a second") {
                LiveField(value: rate, range: 0.001...240, show: { Words.plain($0, digits: 3) }) { take(.perSecond($0)) }.accessibilityLabel("Pictures a second")
            }
        case .keyFrames:
            Rectangle().fill(Theme.line).frame(height: 1)
            SettingNote(text: Text("The frames the film keeps whole. Done in seconds, and they sit where the film put them.")).padding(.top, 9)
        case .scenes(let change):
            scenes(change)
        case .moment(let second):
            SettingRow("At") {
                LiveField(value: second, range: 0...max(info.duration ?? .infinity, 0), width: 86, read: Timecode.seconds, show: { Timecode.text($0) }) { take(.moment($0)) }.accessibilityLabel("At")
            }
        }
    }

    private static let changes: [Double] = [0.15, 0.3, 0.5]

    private func scenes(_ change: Double) -> some View {
        // A preset of one's own may have any other.
        let step = Self.changes.indices.min { abs(Self.changes[$0] - change) < abs(Self.changes[$1] - change) } ?? 1
        let name: LocalizedStringKey = switch step { case 0: "Small changes too"; case 1: "Clear cuts"; default: "Hard cuts only" }
        return VStack(spacing: 4) {
            SettingRow("Notices") { Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text) }
            Slider(value: Binding(get: { Double(step) }, set: { take(.scenes(Self.changes[min(max(Int($0.rounded()), 0), 2)])) }), in: 0...2, step: 1) { Text("Notices") }
                .labelsHidden()
                .controlSize(.small)
                .accessibilityValue(Text(name))
        }
        .padding(.bottom, 9)
    }

    /// How many there will be, and how large.
    private var sum: some View {
        VStack(spacing: 0) {
            if way != .oneIn { Rectangle().fill(Theme.line).frame(height: 1) }
            Group {
                if way == .scenes {
                    Text("As many as there are scenes")
                } else if let count = job.pictureCount {
                    Text(verbatim: Words.pictures(count, job.frames?.bytes))
                } else if job.canStart, job.frames == nil {
                    SkeletonBlock(width: 130, height: 9).frame(height: 15).skeleton()
                }
            }
            .font(.system(size: 12.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
        }
    }
}

/// The first frames of a film as marks, with those that are taken standing out.
private struct FrameRuler: View {
    let step: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<40, id: \.self) { number in
                let isTaken = number % step == 0
                Capsule().fill(isTaken ? Theme.accent : Theme.track).frame(width: isTaken ? 4 : 2, height: isTaken ? 24 : 9)
                if number < 39 { Spacer(minLength: 0) }
            }
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }
}

/// What the files are called and how fine their colours are.
struct FrameFiles: View {
    let job: ConversionJob
    let info: MediaInfo
    let frames: FrameSettings
    let isSingle: Bool
    let change: ((inout ConversionSettings) -> Void) -> Void

    var body: some View {
        if job.settings.format.isLossless, info.video?.bitDepth ?? 8 > 8 {
            SettingRow("Colours") {
                Picker("Colours", selection: Binding(get: { frames.keepsDepth == true }, set: { new in change { $0.frames?.keepsDepth = new ? true : nil } })) {
                    Text("8 bit").tag(false)
                    Text("16 bit").tag(true)
                }
            }
        }
        if isSingle, let names = QueueController.shared.names(of: job) {
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("In a new folder").foregroundStyle(Theme.secondaryText).padding(.bottom, 2)
                Text(verbatim: names.first).foregroundStyle(Theme.text)
                if let last = names.last, last != names.first { Text(verbatim: "… " + last).foregroundStyle(Theme.text) } else if names.last == nil { Text(verbatim: "…").foregroundStyle(Theme.text) }
            }
            .font(.system(size: 12))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .help(Text(verbatim: names.folder))
            .accessibilityElement(children: .combine)
        }
    }
}
