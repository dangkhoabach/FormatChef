import AppKit
import SwiftUI

/// FormatChef's colours, light and dark, taken from the green of its icon.
/// Text on each of them has a contrast of 4.5:1 or more.
enum Theme {
    static let windowColor = nsColor(light: 0xF9FBF9, dark: 0x131613)
    static let window = Color(nsColor: windowColor)
    static let sidebar = color(light: 0xEFF3EF, dark: 0x191E18)
    static let card = color(light: 0xFFFFFF, dark: 0x1E231D)
    /// A tag or a pop-up button on a card.
    static let well = color(light: 0xEDF2ED, dark: 0x292F28)
    static let line = color(light: 0xE0E6E0, dark: 0x2E342D)
    /// The bar of the original, and the empty part of a bar.
    static let track = color(light: 0xC7D2C6, dark: 0x40473F)

    static let text = color(light: 0x192018, dark: 0xF4F6F3)
    static let secondaryText = color(light: 0x535D52, dark: 0xAAB4A9)
    static let tertiaryText = color(light: 0x616B60, dark: 0x959F94)

    /// Fills only, under `onAccent` text.
    static let accent = color(light: 0x5CC94A, dark: 0x7FDB6C)
    static let onAccent = color(light: 0x07260A, dark: 0x07260A)
    /// The accent as text, links and outlines.
    static let accentText = color(light: 0x1D6F22, dark: 0x7FDB6C)
    /// Behind what is selected.
    static let selection = color(light: 0xDDF4D8, dark: 0x22381F)

    static let warning = color(light: 0x8A4B00, dark: 0xFFC46B)
    static let danger = color(light: 0xB3261E, dark: 0xFF9A91)
    static let good = color(light: 0x0B6B45, dark: 0x4ADE80)

    static func color(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: nsColor(light: light, dark: dark))
    }

    private static func nsColor(light: UInt32, dark: UInt32) -> NSColor {
        func make(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let lightColor = make(light), darkColor = make(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor }
    }
}

extension View {
    /// The theme for everything in a window or panel: groups are cards, and
    /// lists and forms show the window's colour behind them. Checkboxes,
    /// switches and segments take the asset catalog's AccentColor, a green
    /// dark enough for the white macOS writes on it. The colour of the text
    /// is not set here: macOS would fill buttons and pop-up menus with it.
    func themed() -> some View {
        groupBoxStyle(CardGroupBoxStyle())
            .scrollContentBackground(.hidden)
    }

    func card() -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
    }

    /// A button beside the main one.
    @ViewBuilder
    func sideButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// A menu as wide as it can be: it doesn't follow its label there.
    @ViewBuilder
    func wide() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { frame(maxWidth: .infinity) }
    }

    /// The selection of a list row, in place of the one macOS draws: that
    /// one is as strong as the accent, and the row's own colours can't be
    /// read on it.
    func selectionBackground(_ isSelected: Bool) -> some View {
        background(SystemSelectionRemover())
            .listRowBackground(isSelected ? RoundedRectangle(cornerRadius: 10).fill(Theme.selection).padding(.horizontal, 10) : nil)
    }

    /// A button that reads as a link.
    func linkButton() -> some View { buttonStyle(LinkButtonStyle()) }

    /// A small word beside a name: "Check first", "Permanent".
    func badge(in color: Color) -> some View {
        font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

/// The one main button of a page: Liquid Glass from macOS 26, the prominent
/// button before it. Written dark on the accent, where macOS would write in
/// white.
struct MainButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    /// As wide as it can be, in the menu bar panel.
    var fillsWidth = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey, systemImage: String? = nil, fillsWidth: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.fillsWidth = fillsWidth
        self.action = action
    }

    var body: some View {
        if #available(macOS 26, *) {
            button.buttonStyle(.glassProminent).tint(Theme.accent).buttonBorderShape(.capsule)
        } else {
            button.buttonStyle(.borderedProminent).tint(Theme.accent)
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
                Text(title)
            }
            .fontWeight(.semibold)
            .foregroundStyle(isEnabled ? Theme.onAccent : Theme.secondaryText)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
    }
}

/// Every `GroupBox` of the pages is drawn as a card.
struct CardGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.content
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }
}

/// A link in the accent: macOS writes its own in blue.
private struct LinkButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.accentText)
            .underline(isHovered)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// Something in the title bar without the glass macOS 26 puts behind buttons.
struct PlainToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder let content: Content

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: placement) { content }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { content }
        }
    }
}

/// The parts of a page, in the title bar. A segmented `Picker` gives every part the same width there, whatever it says,
/// and its chosen part doesn't follow the round ends of the glass.
struct ToolbarTabs<Tab: Hashable>: View {
    private let title: LocalizedStringKey
    @Binding private var selection: Tab
    private let tabs: [Tab]
    private let name: (Tab) -> LocalizedStringKey

    init(_ title: LocalizedStringKey, selection: Binding<Tab>, tabs: [Tab], name: @escaping (Tab) -> LocalizedStringKey) {
        self.title = title
        _selection = selection
        self.tabs = tabs
        self.name = name
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                let isChosen = tab == selection
                Button { selection = tab } label: {
                    Text(name(tab))
                        .fontWeight(isChosen ? .semibold : .regular)
                        .foregroundStyle(isChosen ? Theme.accentText : Theme.text)
                        .padding(.horizontal, 13)
                        .frame(height: 28)
                        .background(isChosen ? Theme.selection : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Pushes the buttons after it to the right end of the title bar.
struct ToolbarGap: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .primaryAction) { Spacer() }
        }
    }
}

/// Turns off the selection macOS draws in the list the view is a row of.
/// The list still selects, by mouse and by keyboard.
private struct SystemSelectionRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // Not in the list yet when it is made.
        DispatchQueue.main.async {
            var parent = view.superview
            while let current = parent, !(current is NSTableView) { parent = current.superview }
            (parent as? NSTableView)?.selectionHighlightStyle = .none
        }
    }
}
