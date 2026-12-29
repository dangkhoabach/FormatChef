import FormatChefCore
import SwiftUI

/// Sidebar and page, as in the author's other apps.
struct ContentView: View {
    @Bindable private var navigation = AppNavigationState.shared
    @FocusState private var sidebarFocused: Bool
    private let queue = QueueController.shared.queue

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { navigation.sidebarSelection },
                set: { if let new = $0 { navigation.sidebarSelection = new } }
            )) {
                ForEach(SidebarSection.groups, id: \.sections) { group in
                    Section { rows(group.sections) } header: { Text(group.title).foregroundStyle(Theme.secondaryText) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarSettingsRow(isSelected: navigation.sidebarSelection == .settings) { navigation.sidebarSelection = .settings }
                    .background(Theme.sidebar)
            }
            .background(Theme.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 260)
            .focused($sidebarFocused)
        } detail: {
            ZStack {
                switch navigation.sidebarSelection {
                case .builtIn: BuiltInPresetsPage()
                case .own: OwnPresetsPage()
                case .folders: WatchedFoldersPage()
                case .settings: SettingsView()
                default: QueuePage(section: navigation.sidebarSelection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The title bar is clear: without this, what scrolls under it runs through the title.
            .overlay(alignment: .top) {
                Color.clear.frame(height: 0).background(Theme.window, ignoresSafeAreaEdges: .top)
            }
            .background(Theme.window)
            .toolbar {
                PlainToolbarItem(placement: .navigation) {
                    Text(navigation.sidebarSelection.title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .fixedSize()
                        .padding(.leading, 8)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .themed()
        .frame(minWidth: 920, minHeight: 560)
        .onAppear { sidebarFocused = true }
    }

    private func rows(_ sections: [SidebarSection]) -> some View {
        ForEach(sections) { section in
            let isSelected = section == navigation.sidebarSelection
            Label {
                HStack {
                    Text(section.title).fontWeight(isSelected ? .semibold : .regular)
                    Spacer(minLength: 4)
                    figure(section)
                }
            } icon: {
                Image(systemName: section.systemImage).foregroundStyle(isSelected ? Theme.accentText : Theme.secondaryText)
            }
            .foregroundStyle(Theme.text)
            .tag(section)
            .selectionBackground(isSelected)
        }
    }

    @ViewBuilder
    private func figure(_ section: SidebarSection) -> some View {
        let count = switch section {
        case .own: PresetStore.shared.own.count
        case .folders: WatchedFolders.shared.folders.count(where: \.isOn)
        case .all: queue.jobs.count
        default: section.files(queue.sum)?.count ?? 0
        }
        if count > 0 {
            Text(count, format: .number)
                .font(.caption.weight(section == .failed || section == .working ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(section == .failed ? Theme.danger : section == .working ? Theme.accentText : Theme.secondaryText)
        }
    }
}
