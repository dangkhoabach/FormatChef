import FormatChefCore
import SwiftUI

/// Asks before more pictures are written than anybody would want by mistake.
struct LargeOutputConfirm: View {
    let job: ConversionJob
    private let controller = QueueController.shared

    private var count: Int? { job.frames?.files }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group { if let count { Text("Write \(count) pictures?") } else { Text("Write very many pictures?") } }
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 3) {
                if let bytes = job.frames?.bytes, let folder = controller.names(of: job)?.folder {
                    Text("They take about \(Words.size(bytes)) and go into the new folder “\(folder)”.").lineLimit(3)
                }
                if let free = job.freeBytes { Text("\(Words.size(free)) are free on this disk.") }
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.top, 9)
            if let fewer {
                HStack(spacing: 8) {
                    Image(systemName: "photo").foregroundStyle(Theme.accentText).accessibilityHidden(true)
                    Text("A picture every second would be \(fewer).").foregroundStyle(Theme.text)
                }
                .padding(.top, 13)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { controller.answer(job, writes: false) }.keyboardShortcut(.cancelAction).sideButton()
                MainButton("Write Pictures") { controller.answer(job, writes: true) }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .font(.system(size: 13))
        .monospacedDigit()
        .padding(22)
        .frame(width: 440, height: 244, alignment: .topLeading)
        .background(Theme.window)
    }

    /// Mostly it is every frame that was asked for by mistake.
    private var fewer: Int? {
        guard let info = job.info, let count else { return nil }
        var settings = job.settings
        settings.frames?.mode = .perSecond(1)
        return FramesPlanner.count(info, settings: settings, options: job.options).flatMap { $0 * 2 <= count ? $0 : nil }
    }
}
