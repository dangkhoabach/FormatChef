import FormatChefCore
import SwiftUI
import UserNotifications

/// Every change applies at once.
struct SettingsView: View {
    @AppStorage(ThemePreference.key) private var themeRaw = ThemePreference.system.rawValue
    @AppStorage("languagePreference") private var languageRaw = AppLocale.systemDefault.rawValue
    @State private var loginItemEnabled = LoginItemManager.shared.isEnabled
    @State private var loginItemNeedsApproval = LoginItemManager.shared.requiresApproval
    @State private var loginItemError: String?
    /// Sparkle's own preference; its prompt can change it after the page was built.
    @State private var automaticUpdateChecks = AppUpdater.automaticallyChecksForUpdates
    @State private var notificationsAreRefused = false
    @State private var isShowingLicences = false
    private let store = SettingsStore.shared
    private static let terminalCommand = "sudo mkdir -p /usr/local/bin && sudo ln -sf '\(Bundle.main.resourceURL!.appendingPathComponent("formatchef").path)' /usr/local/bin/formatchef"

    var body: some View {
        Form {
            if store.saveFailed {
                Label("Your choices can't be saved: the disk may be full, or the folder of FormatChef's settings can't be written.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Theme.warning)
            }

            Section("Files") {
                LabeledContent { FolderMenu() } label: { Text("New files go") }
                Text("The original is never changed, moved or deleted. When there is a file of the same name, the new one gets a number.").caption()
                NameRow()
                Toggle("Keep the dates of the original", isOn: Binding(get: { store.settings.keepsDates }, set: { store.settings.keepsDates = $0 }))
                Picker("Files from Finder's Quick Action and the menu bar icon", selection: Binding(get: { store.settings.asksFirst }, set: { store.settings.asksFirst = $0 })) {
                    Text("Ask what to make").tag(true)
                    Text("Convert at once").tag(false)
                }
                Toggle("Tell me when everything is done", isOn: Binding(get: { store.settings.notifies }, set: { setNotifies($0) }))
                if notificationsAreRefused {
                    HStack(alignment: .firstTextBaseline) {
                        Text("macOS doesn't let FormatChef send notifications.").font(.caption).foregroundStyle(Theme.warning)
                        Spacer()
                        Button("Open System Settings") { openNotificationSettings() }
                    }
                }
            }

            Section("Appearance") {
                Picker("Theme", selection: $themeRaw) {
                    ForEach(ThemePreference.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                Picker("Language", selection: Binding(get: { AppLocale(rawValue: languageRaw) ?? .systemDefault }, set: { languageRaw = $0.rawValue })) {
                    Text(verbatim: "VI").tag(AppLocale.vi)
                    Text(verbatim: "EN").tag(AppLocale.en)
                }
                .pickerStyle(.segmented)
            }

            Section("General") {
                Toggle("Launch at Login", isOn: Binding(get: { loginItemEnabled }, set: { setLoginItem($0) }))
                if loginItemNeedsApproval {
                    Label("Waiting for your approval in System Settings › General › Login Items.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
                if let loginItemError { Text(verbatim: loginItemError).font(.caption).foregroundStyle(Theme.danger) }
                Text("With its window closed FormatChef stays in the menu bar and goes on converting.").caption()
            }

            Section("Terminal") {
                Text("FormatChef also converts from Terminal and scripts. Run this once to use it as “formatchef”:").caption()
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: Self.terminalCommand).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.terminalCommand, forType: .string)
                    }
                }
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { automaticUpdateChecks },
                    set: {
                        automaticUpdateChecks = $0
                        AppUpdater.automaticallyChecksForUpdates = $0
                    }
                ))
                Text("Asks updates.dangkhoabach.vn once a day for a new version. It is the only connection FormatChef makes.").caption()
                HStack {
                    Spacer()
                    Button("Check Now") { AppUpdater.checkForUpdates() }
                }
            }

            Section("Third-Party Software") {
                Text("FFmpeg does the work on video and sound, and libjxl writes JPEG XL. They and the libraries in them have licences of their own.").caption()
                HStack {
                    Spacer()
                    Button("Show Licences…") { isShowingLicences = true }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            automaticUpdateChecks = AppUpdater.automaticallyChecksForUpdates
            readNotificationAnswer()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in readNotificationAnswer() }
        .onChange(of: themeRaw) { _, _ in ThemePreference.apply() }
        .sheet(isPresented: $isShowingLicences) { LicencesSheet().inAppLanguage() }
    }

    // MARK: - Notifications

    private func setNotifies(_ isOn: Bool) {
        store.settings.notifies = isOn
        guard isOn else { return notificationsAreRefused = false }
        Task { notificationsAreRefused = !(await NotificationManager.shared.requestAuthorization()) }
    }

    private func readNotificationAnswer() {
        guard store.settings.notifies, !AppPaths.isTestHost else { return notificationsAreRefused = false }
        Task { notificationsAreRefused = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied }
    }

    private func openNotificationSettings() {
        guard let bundleID = Bundle.main.bundleIdentifier, let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)") else { return }
        NSWorkspace.shared.open(url)
    }

    private func setLoginItem(_ enabled: Bool) {
        do {
            if enabled {
                loginItemNeedsApproval = try LoginItemManager.shared.enable()
            } else {
                try LoginItemManager.shared.disable()
                loginItemNeedsApproval = false
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        loginItemEnabled = LoginItemManager.shared.isEnabled
    }
}

private extension Text {
    func caption() -> some View { font(.caption).foregroundStyle(Theme.secondaryText) }
}

/// Shown as written, in English.
private struct LicencesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private static let paragraphs = (Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
        .components(separatedBy: "\n\n")

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                // In pieces: one text of this length takes seconds to lay out.
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.paragraphs.indices, id: \.self) { Text(verbatim: Self.paragraphs[$0]).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .padding(16)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 660, height: 500)
        .background(Theme.window)
    }
}

/// How new files are named, with an example of it.
private struct NameRow: View {
    private let store = SettingsStore.shared
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                TextField("", text: $text, prompt: Text(verbatim: NameTemplate.standard.text))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .autocorrectionDisabled()
                    .frame(width: 260)
                    .focused($isFocused)
                    .accessibilityLabel("Named after")
                Menu {
                    ForEach(NameTemplate.Place.allCases, id: \.self) { place in
                        Button { text += (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + place.text } label: { Text(verbatim: "\(Words.place(place))  \(place.text)") }
                    }
                } label: { Text("Add") }
                    .fixedSize()
            }
        } label: { Text("Named after") }
            .onAppear { text = store.settings.nameTemplate ?? NameTemplate.standard.text }
            .onChange(of: text) { _, new in
                let isStandard = new.trimmingCharacters(in: .whitespaces).isEmpty || new == NameTemplate.standard.text
                store.settings.nameTemplate = isStandard ? nil : new
            }
            // Left empty, it is the original's name again.
            .onChange(of: isFocused) { _, isFocused in if !isFocused, text.trimmingCharacters(in: .whitespaces).isEmpty { text = NameTemplate.standard.text } }
        Text("For example: \(example)").caption()
    }

    private var example: String {
        let day = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        return NameTemplate(text).baseName([
            .name: String(localized: "Beach", bundle: AppLocale.bundle), .created: "2026-06-21", .date: day, .time: "14.30",
            .preset: Preset.initial(for: .video).title, .format: "MP4", .codec: "H264", .size: "1920x1080", .number: "01",
        ]) + ".mp4"
    }
}
