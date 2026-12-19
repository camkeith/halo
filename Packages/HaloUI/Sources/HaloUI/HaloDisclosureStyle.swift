import SwiftUI

/// The system's disclosure arrow ignores every color setting: pale gray in light, white in dark. This one is drawn in
/// the label's ink, and the whole label opens it. SwiftUI still gives VoiceOver the disclosure, its state and its press.
struct HaloDisclosureStyle: DisclosureGroupStyle {
    /// The ink of the label beside the arrow.
    let ink: ColorToken
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: HaloTokens.Motion.quick)) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack(spacing: HaloTokens.Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(ink.color)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    configuration.label
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // A label that is a heading stays one for VoiceOver, as with the system's arrow.
            .accessibilityRemoveTraits(.isButton)
            if configuration.isExpanded { configuration.content }
        }
    }
}
