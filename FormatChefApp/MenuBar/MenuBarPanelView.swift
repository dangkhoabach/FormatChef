import FormatChefCore
import SwiftUI

/// The menu bar panel: how long it still takes, what is being converted, and a footer with the app-level actions.
struct MenuBarPanelView: View {
    static let width: CGFloat = 360
    static let maximumHeight: CGFloat = 640

    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue

    var body: some View {
        // Not part of a SwiftUI scene, so the in-app language is applied here rather than inherited.
        MenuBarPanelContent()
            .id(languageRaw)
            .environment(\.locale, (AppLocale(rawValue: languageRaw) ?? .systemDefault).locale)
            .themed()
            .frame(width: Self.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                StatusBarController.shared.fitPanel(height: height)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Theme.sidebar)
    }
}

/// How tall the panel may be on the screen it opens on, under the menu bar.
@MainActor
@Observable
final class PanelRoom {
    static let shared = PanelRoom()
    var height = MenuBarPanelView.maximumHeight
}

private struct MenuBarPanelContent: View {
    private let controller = QueueController.shared
    private var queue: ConversionQueue { controller.queue }
    /// More than these would only push the footer away; the window has the rest.
    private static let rows = 6

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "FormatChef").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.text)
                Spacer()
                if queue.sum.isWorking {
                    Text("\(queue.sum.batchFinished) of \(queue.sum.batch) done").badge(in: Theme.accentText).monospacedDigit()
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)
            VStack(spacing: 12) {
                if queue.jobs.isEmpty { nothing } else { QueueSummary(isCompact: true) }
                let listed = listed
                if !listed.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(listed.prefix(Self.rows)) { job in
                            row(job)
                            if job.id != listed.prefix(Self.rows).last?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                        }
                    }
                    .card()
                    if listed.count > Self.rows {
                        Text("and \(listed.count - Self.rows) more").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    }
                }
                let failed = queue.sum.failed.count
                if failed > 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.danger).accessibilityHidden(true)
                        Text("\(failed) files could not be converted").font(.system(size: 12.5)).foregroundStyle(Theme.text)
                        Spacer()
                        Button("Show") { WindowPresenter.show(.failed) }.sideButton().controlSize(.small)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            Divider()
            footer
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nothing to convert").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Text("Add files here, or drop them on the window or the Dock icon.").font(.system(size: 12.5)).foregroundStyle(Theme.secondaryText)
            MainButton("Choose files…", systemImage: "plus", fillsWidth: true) {
                WindowPresenter.show(.all)
                DispatchQueue.main.async { controller.chooseFiles() }
            }
            .controlSize(.large)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// What runs, then what waits.
    private var listed: [ConversionJob] {
        let sum = queue.sum, working = queue.jobs.filter { sum.working.contains($0.id) }
        return working.filter { sum.active.contains($0.id) } + working.filter { !sum.active.contains($0.id) }
    }

    private func row(_ job: ConversionJob) -> some View {
        HStack(spacing: 9) {
            Image(systemName: job.info?.kind.systemImage ?? "doc")
                .font(.system(size: 12))
                .foregroundStyle(job.isActive ? Theme.accentText : Theme.secondaryText)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(verbatim: job.name)
                .fontWeight(job.isActive ? .semibold : .regular)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            if job.isActive {
                Text(verbatim: Words.percent(job.progress.fraction)).fontWeight(.semibold).foregroundStyle(Theme.text)
                if let seconds = job.progress.secondsLeft { Text(verbatim: Words.duration(seconds)).foregroundStyle(Theme.secondaryText) }
            } else {
                Text("waiting").foregroundStyle(Theme.secondaryText)
            }
        }
        .font(.system(size: 12.5))
        .monospacedDigit()
        .padding(.horizontal, 13)
        .frame(height: 36)
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 2) {
            footerButton("Show FormatChef", systemImage: "macwindow") { WindowPresenter.showMainWindow() }
            footerButton("Settings…", systemImage: "gearshape") { WindowPresenter.showSettings() }
            footerButton("Check for Updates…", systemImage: "arrow.triangle.2.circlepath") { AppUpdater.checkForUpdates() }
            Spacer()
            footerButton("Quit FormatChef", systemImage: "power") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func footerButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 13)).frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.secondaryText)
        .help(title)
        .accessibilityLabel(title)
    }
}
