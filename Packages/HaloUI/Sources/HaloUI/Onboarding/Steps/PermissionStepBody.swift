import SwiftUI

/// The typing and Input Monitoring steps' body: the permission row and the written path to the pane (design.md
/// D5 "Broken anchors").
struct PermissionStepBody: View {
    let state: OnboardingViewState
    let actions: OnboardingActions

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            PermissionRow(state: state)
            if !state.guideLines.isEmpty {
                GuideLinesView(lines: state.guideLines)
            }
            if let inline = state.inlineButton {
                Button(inline.title) { actions.perform(inline, asPrimary: false) }
                    .buttonStyle(HaloButtonStyle(.secondary))
            }
        }
    }
}

/// One permission with its state: the glyph, the name, and the state words as the element's value (D14).
struct PermissionRow: View {
    let state: OnboardingViewState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let name = state.permissionName, let value = state.permissionValue {
            HStack(spacing: HaloTokens.Spacing.sm) {
                ZStack {
                    StatusGlyph(state.permissionStatus)
                        .id(state.permissionStatus)
                        .transition(
                            .asymmetric(
                                insertion: reduceMotion ? .opacity : .scale(scale: 1.04).combined(with: .opacity),
                                removal: .identity))
                }
                .animation(
                    .easeOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.stamp),
                    value: state.permissionStatus
                )
                Text(name)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Spacer(minLength: HaloTokens.Spacing.md)
                Text(value)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .frame(minHeight: 24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(value)
        }
    }
}
