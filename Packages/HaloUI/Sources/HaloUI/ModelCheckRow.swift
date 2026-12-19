import SwiftUI

/// One not-yet-downloaded model. The whole row toggles. Checked rows are ink, unchecked rows are ink-2.
/// The checkbox is graphite. There is no border, shadow, or selected fill.
/// VoiceOver hears one checkbox with the name, role and size, as the row shows them.
struct ModelCheckRow: View {
    let name: String
    let detail: String
    let checked: Bool
    let action: () -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { checked }, set: { _ in action() })) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(name)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle((checked ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
                Text(detail)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .toggleStyle(ModelCheckStyle())
        .accessibilityLabel(ModelDownloadCopy.checkLabel(name: name, detail: detail))
    }
}

/// The row's drawing: the graphite box, the label, and a quiet hover fill.
private struct ModelCheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        CheckRow(configuration: configuration)
    }

    private struct CheckRow: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
                    Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                        .font(.system(size: 16))
                        .symbolRenderingMode(.palette)
                        // The check, then its box; an empty box has one layer.
                        .foregroundStyle(
                            (configuration.isOn ? HaloTokens.Color.onGraphite : HaloTokens.Color.graphite).color,
                            HaloTokens.Color.graphite.color
                        )
                        .accessibilityHidden(true)
                    configuration.label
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
        }
    }
}
