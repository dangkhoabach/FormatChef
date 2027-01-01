import FormatChefCore
import SwiftUI
import UniformTypeIdentifiers

/// One file of the list: what it is, what it becomes, and how far along it is.
struct JobCard: View {
    let job: ConversionJob
    let isSelected: Bool
    private let controller = QueueController.shared

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            JobPicture(job: job, size: CGSize(width: 78, height: 48))
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: job.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(Text(verbatim: (job.isJoined ? job.options.joined.map(\.source.path) : [job.source.path]).joined(separator: "\n")))
                        details
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    JobStatus(job: job)
                    buttons
                }
                outcome
            }
        }
        .padding(EdgeInsets(top: 12, leading: 13, bottom: 12, trailing: 10))
        .background(isSelected ? Theme.selection : Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isSelected ? Theme.accentText : Theme.line))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var details: some View {
        if let info = job.info {
            Text(verbatim: Words.summary(job, info))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .help(Text(verbatim: Words.summary(job, info)))
        } else if let count = job.pictureCount {
            Text(verbatim: Words.pictures(count)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondaryText)
        } else if job.state == .reading {
            SkeletonBlock(width: 210, height: 9).frame(height: 15).skeleton()
        }
    }

    @ViewBuilder
    private var outcome: some View {
        switch job.state {
        // It says how many pictures there are, and that they are being read.
        case .reading where job.isSequence: EmptyView()
        case .reading:
            VStack(alignment: .leading, spacing: 5) {
                SkeletonBlock(height: 9)
                SkeletonBlock(width: 120, height: 9)
            }
            .padding(.trailing, 88)
            .skeleton()
        case .unusable(let failure), .failed(let failure):
            message(Words.reason(failure), in: Theme.danger)
        case .ready where !job.fits:
            message(Words.misfit(job), in: Theme.warning)
        case .ready where job.lacksRoom:
            message(Words.lacksRoom(job), in: Theme.warning)
        case .ready where job.needsConfirmation && job.origin != .user:
            message(Words.tooMany(job), in: Theme.warning)
        case .running where job.isSequence, .paused where job.isSequence:
            // How large the film gets shows only once it is there.
            GeometryReader { room in
                Capsule().fill(Theme.track).overlay(alignment: .leading) {
                    Theme.accent.frame(width: room.size.width * written)
                }
                .clipShape(Capsule())
            }
            .frame(height: 9)
            .accessibilityHidden(true)
        default:
            if let before = job.originalBytes {
                SizeBars(before: before, after: job.expectedBytes, written: written, isFinal: isDone, keepsRoom: !job.isSequence)
                if case .done(let result) = job.state {
                    if let seconds = result.breaksOffAt { message(Words.breaksOff(at: seconds), in: Theme.warning) }
                    if result.originalIsDamaged { message(Words.damagedPicture, in: Theme.warning) }
                }
                if let info = job.info {
                    ForEach(CommandPlanner.leftOut(info, settings: job.settings, options: job.options), id: \.self) { message(Words.leftOut($0), in: Theme.secondaryText) }
                }
            }
        }
    }

    private func message(_ text: String, in color: Color) -> some View {
        Text(verbatim: text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(color).lineLimit(3).textSelection(.enabled)
    }

    private var isDone: Bool { if case .done = job.state { true } else { false } }

    private var written: Double {
        if isDone { return 1 }
        return job.isActive && job.progress.stage == .converting ? job.progress.fraction : 0
    }

    // MARK: - Buttons

    private var buttons: some View {
        HStack(spacing: 0) {
            switch job.state {
            case .done(let result) where result.pictureCount != nil:
                button("Open the folder", "folder") { NSWorkspace.shared.open(result.file) }
            case .ready where job.needsConfirmation && job.canStart && job.origin != .user:
                Button("Look at it…") { controller.ask([job.id]) }.sideButton().controlSize(.small).padding(.trailing, 4)
            case .done(let result):
                button("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
            case .failed, .cancelled:
                button("Try again", "arrow.clockwise") { controller.retry([job.id]) }
            default:
                EmptyView()
            }
            if job.isActive || job.state == .waiting {
                button("Stop", "xmark") { controller.cancel([job.id]) }
            } else {
                button("Take off the list", "xmark") { controller.remove([job.id]) }
            }
        }
    }

    private func button(_ title: LocalizedStringKey, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// How a file is doing, to the right of its name.
struct JobStatus: View {
    let job: ConversionJob

    var body: some View {
        switch job.state {
        case .running:
            VStack(alignment: .trailing, spacing: 1) {
                if job.progress.stage == .measuring {
                    Text("Listening").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                } else if case .trying = job.progress.stage {
                    Text("Trying sizes").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                } else {
                    Text(verbatim: Words.percent(job.progress.fraction)).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.text)
                    if let seconds = job.progress.secondsLeft {
                        Text("\(Words.duration(seconds)) left").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        case .reading where job.isSequence: chip("Reading", "clock")
        case .paused: chip("Paused", "pause")
        case .waiting: chip("Waiting", "clock")
        case .cancelled: chip("Stopped", "stop")
        case .done: chip("Done", "checkmark", color: Theme.good)
        default: EmptyView()
        }
    }

    private func chip(_ title: LocalizedStringKey, _ systemImage: String, color: Color = Theme.secondaryText) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage).imageScale(.small).accessibilityHidden(true)
            Text(title)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .frame(height: 21)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

extension UTType {
    /// A file of the list being moved to another place in it.
    static let listedJob = UTType(exportedAs: "com.dangkhoabach.formatchef.job")
}
