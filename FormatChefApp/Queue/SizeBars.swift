import SwiftUI

/// The app's own picture: the original above, the new file below, on one scale. What is written so far is solid, what is still to come
/// is only an outline. The lower bar is drawn once its size is known or can be told, never before.
struct SizeBars: View {
    let before: Int64
    let after: Int64?
    /// Of the new file: 0 to 1.
    let written: Double
    /// The new file is there; before that its size is an estimate.
    let isFinal: Bool
    var height: CGFloat = 9
    /// Room for the second line, so that nothing moves when its size is known.
    var keepsRoom = true
    var labelWidth: CGFloat = 76

    var body: some View {
        VStack(spacing: height * 0.55) {
            line(before) { Capsule().fill(Theme.track) } label: {
                Text(verbatim: Words.size(before)).foregroundStyle(Theme.secondaryText)
            }
            if after != nil || keepsRoom { line(after ?? 0) {
                GeometryReader { room in
                    Theme.accent.frame(width: room.size.width * min(1, max(0, written)))
                }
                .background(Theme.selection)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Theme.accentText, lineWidth: 1.2))
            } label: {
                if let after {
                    Text(verbatim: (isFinal ? "" : "≈ ") + Words.size(after)).fontWeight(.semibold).foregroundStyle(Theme.text)
                }
            } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(after.map { Text("Before: \(Words.size(before)). After: \(Words.size($0)).") } ?? Text("Before: \(Words.size(before))."))
    }

    private func line(_ bytes: Int64, @ViewBuilder bar: () -> some View, @ViewBuilder label: () -> some View) -> some View {
        HStack(spacing: 12) {
            let bar = bar()
            GeometryReader { room in
                let share = Double(bytes) / Double(max(before, after ?? 0, 1))
                // A tenth of a percent is still there to be seen.
                if bytes > 0 { bar.frame(width: max(height, room.size.width * share)) }
            }
            .frame(height: height)
            label()
                .font(.system(size: 12))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: labelWidth, height: 14, alignment: .trailing)
        }
    }
}
