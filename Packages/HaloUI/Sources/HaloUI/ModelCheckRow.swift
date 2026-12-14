import SwiftUI

/// One not-yet-downloaded model. The whole row toggles. Checked rows are ink, unchecked rows are ink-2.
/// The checkbox is graphite. There is no border, shadow, or selected fill.
struct ModelCheckRow: View {
    let name: String
    let detail: String
    let checked: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(HaloTokens.Color.graphite.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(name)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle((checked ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
                    Text(detail)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background {
                if hovering && isEnabled {
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                        .fill(HaloTokens.Color.selection.color.opacity(0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(name)
        .accessibilityValue(checked ? "Checked" : "Not checked")
    }
}
