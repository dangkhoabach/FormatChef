import AppKit
import FormatChefCore

/// AppKit glue SwiftUI scenes don't expose: the theme, files opened from Finder and dropped on the Dock icon, the updater, staying in
/// the menu bar with no window open, and a question before quitting in the middle of something.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opened by Finder's Quick Action or by Shortcuts, not by somebody who wants to see the window.
    private var isWorkingUnseen = false

    /// Before the files the app may have been opened with.
    func applicationWillFinishLaunching(_ notification: Notification) {
        if !AppPaths.isTestHost { QueueController.shared.store.start() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.start()
        guard !AppPaths.isTestHost else { return }
        ThemePreference.apply()
        _ = NotificationManager.shared
        _ = AppUpdater.shared   // starts Sparkle's scheduled check (the controller is lazy)
        WatchedFolders.shared.start()
        // macOS opens it this way for an action of the Shortcuts app.
        if NSApp.activationPolicy() == .prohibited {
            NSApp.setActivationPolicy(.accessory)
            isWorkingUnseen = true
        }
        // Opened at login, or to convert something for Finder or Shortcuts, the app stays in the menu bar.
        if LoginItemManager.wasOpenedAtLogin() || isWorkingUnseen {
            NSApp.hide(nil)
        } else {
            DispatchQueue.main.async { WindowPresenter.showMainWindow() }
        }
    }

    /// Open With in Finder, and files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if QuickAction.sent {
            isWorkingUnseen = true
            // After the app has started, should this be what started it.
            DispatchQueue.main.async { QueueController.shared.takeFromFinder(urls.filter(\.isFileURL)) }
            return
        }
        QueueController.shared.add(urls.filter(\.isFileURL))
        WindowPresenter.show(.all)
    }

    /// Something may have been deleted in Finder to make room.
    func applicationDidBecomeActive(_ notification: Notification) { QueueController.shared.measureRoom() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        WindowPresenter.showMainWindow()
        // Already handled: AppKit's own reopen would bring the window back without the Dock icon.
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let queue = QueueController.shared.queue
        guard queue.isWorking, !AppPaths.isTestHost else {
            QueueController.shared.store.stop()
            return .terminateNow
        }
        let bundle = AppLocale.bundle
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit while files are being converted?", bundle: bundle)
        alert.informativeText = String(localized: "The unfinished ones stay in the list and start over the next time. The originals and the files already done are safe.", bundle: bundle)
        alert.addButton(withTitle: String(localized: "Quit", bundle: bundle))
        alert.addButton(withTitle: String(localized: "Keep converting", bundle: bundle))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        QueueController.shared.store.stop()
        Task {
            await queue.shutDown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
