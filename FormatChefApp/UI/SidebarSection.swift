import FormatChefCore
import SwiftUI

/// The sidebar: the list of files, whole or in part, and the presets. Settings is pinned at the bottom.
enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case all, working, finished, failed, builtIn, own, settings

    var id: Self { self }

    static var groups: [(title: LocalizedStringKey, sections: [SidebarSection])] {
        [("Queue", [.all, .working, .finished, .failed]), ("Presets", [.builtIn, .own])]
    }

    var isQueue: Bool { [.all, .working, .finished, .failed].contains(self) }

    var title: LocalizedStringKey {
        switch self {
        case .all: "All files"
        case .working: "Working"
        case .finished: "Finished"
        case .failed: "Failed"
        case .builtIn: "Built in"
        case .own: "Yours"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray"
        case .working: "play"
        case .finished: "checkmark"
        case .failed: "exclamationmark.triangle"
        case .builtIn: "star"
        case .own: "person"
        case .settings: "gearshape"
        }
    }

    /// Whether the list shows the file on this page.
    @MainActor
    func shows(_ job: ConversionJob) -> Bool {
        switch (self, job.state) {
        case (.all, _), (.working, .waiting), (.working, .running), (.working, .paused), (.finished, .done), (.failed, .failed), (.failed, .unusable): true
        default: false
        }
    }
}
