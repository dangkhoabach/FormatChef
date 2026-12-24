import AppKit
import FormatChefCore

/// AppKit glue SwiftUI scenes don't expose: the theme, files opened from Finder and dropped on the Dock icon, the updater, staying in
/// the menu bar with no window open, and a question before quitting in the middle of something.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.start()
        guard !AppPaths.isTestHost else { return }
        ThemePreference.apply()
        _ = NotificationManager.shared
        _ = AppUpdater.shared   // starts Sparkle's scheduled check (the controller is lazy)
        // Opened at login the app stays in the menu bar.
        if LoginItemManager.wasOpenedAtLogin() {
            NSApp.hide(nil)
        } else {
            DispatchQueue.main.async { WindowPresenter.showMainWindow() }
        }
    }

    /// Open With in Finder, and files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        QueueController.shared.add(urls.filter(\.isFileURL))
        WindowPresenter.show(.all)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        WindowPresenter.showMainWindow()
        // Already handled: AppKit's own reopen would bring the window back without the Dock icon.
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let queue = QueueController.shared.queue
        guard queue.isWorking, !AppPaths.isTestHost else { return .terminateNow }
        let bundle = AppLocale.bundle
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit while files are being converted?", bundle: bundle)
        alert.informativeText = String(localized: "The unfinished ones are thrown away. The originals and the files already done stay.", bundle: bundle)
        alert.addButton(withTitle: String(localized: "Quit", bundle: bundle))
        alert.addButton(withTitle: String(localized: "Keep converting", bundle: bundle))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await queue.shutDown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
