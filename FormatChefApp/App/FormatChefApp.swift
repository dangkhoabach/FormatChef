import SwiftUI

struct FormatChefApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue
    private let windowDelegate = HideInsteadOfCloseDelegate()

    private var appLocale: AppLocale {
        AppLocale(rawValue: languageRaw) ?? .systemDefault
    }

    var body: some Scene {
        // One window: a Dock-icon reopen or a menu item brings it back
        // rather than making another.
        Window(Text(verbatim: "FormatChef"), id: WindowPresenter.mainWindowID) {
            ContentView()
                .background(WindowAccessor(delegate: windowDelegate))
                .environment(\.locale, appLocale.locale)
        }
        // The menu is outside the window's `\.locale`: its titles come from
        // the in-app language's table, read again when the language changes.
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(menuTitle("About FormatChef")) { AboutWindow.show() }
            }
            CommandGroup(after: .appInfo) {
                Button(menuTitle("Check for Updates…")) { AppUpdater.checkForUpdates() }
            }
            // Settings is a page of the main window, not a separate scene.
            // Deferred a run-loop turn: changing the sidebar selection while
            // AppKit's menu is still tracking left the sidebar unresponsive
            // in a sibling app.
            CommandGroup(replacing: .appSettings) {
                Button(menuTitle("Settings…")) {
                    DispatchQueue.main.async { WindowPresenter.showSettings() }
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            // There is no help book: macOS's own item would only say so.
            CommandGroup(replacing: .help) {
                Link(menuTitle("FormatChef on GitHub"), destination: URL(string: "https://github.com/dangkhoabach/FormatChef")!)
            }
            // One main window: no File › New Window.
            CommandGroup(replacing: .newItem) {
                Button(menuTitle("Add Files…")) {
                    WindowPresenter.show(.all)
                    DispatchQueue.main.async { QueueController.shared.chooseFiles() }
                }
                .keyboardShortcut("o", modifiers: .command)
                Button(menuTitle("New Video from Pictures…")) {
                    WindowPresenter.show(.all)
                    DispatchQueue.main.async { QueueController.shared.choosePictures() }
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button(menuTitle("Convert")) { QueueController.shared.start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(QueueController.shared.queue.sum.ready == 0)
                Button(QueueController.shared.queue.isPaused ? menuTitle("Go on") : menuTitle("Pause")) { QueueController.shared.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(!QueueController.shared.queue.sum.isWorking)
            }
        }
    }

    private func menuTitle(_ key: String.LocalizationValue) -> String {
        _ = languageRaw
        return String(localized: key, bundle: AppLocale.bundle)
    }
}
