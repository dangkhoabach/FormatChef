import Observation

/// The sidebar's selection, shared between the window and what opens a page from outside it: menu items, the menu bar panel, notifications.
@MainActor
@Observable
final class AppNavigationState {
    static let shared = AppNavigationState()

    var sidebarSelection: SidebarSection = .all

    private init() {}
}
