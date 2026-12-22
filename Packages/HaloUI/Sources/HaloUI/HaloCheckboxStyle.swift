import SwiftUI

/// The checkbox of Halo's sheets. The system's empty box has no edge on `ground`, so this one draws it: `border` is at
/// least 3:1 on every ground in light and dark. VoiceOver and Full Keyboard Access get the system's checkbox.
public struct HaloCheckboxStyle: ToggleStyle {
    static let side: CGFloat = 14

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Box(configuration: configuration)
    }

    private struct Box: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    box.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    configuration.label
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.5)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
            }
        }

        @ViewBuilder private var box: some View {
            let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
            shape
                .fill((configuration.isOn ? HaloTokens.Color.graphite : HaloTokens.Color.surface).color)
                .overlay {
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(HaloTokens.Color.onGraphite.color)
                    } else {
                        shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1)
                    }
                }
                .frame(width: HaloCheckboxStyle.side, height: HaloCheckboxStyle.side)
        }
    }
}

extension ToggleStyle where Self == HaloCheckboxStyle {
    static var haloCheckbox: HaloCheckboxStyle { HaloCheckboxStyle() }
}
