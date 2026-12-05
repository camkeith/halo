import SwiftUI

/// The Any app step's body (add-dictation design.md D12, D14): the Globe line with Open Keyboard Settings while
/// ready or after a message; "Listening in <App>" with the gold Listening label and the timer; "Writing"; the
/// hallmark after a typed dictation; the Input Monitoring or Microphone row with the written path.
struct AnywhereStepBody: View {
    let state: OnboardingViewState
    let actions: OnboardingActions

    var body: some View {
        switch state.anywherePhase {
        case .ready, .message:
            if let globe = state.globeLine {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Text(globe)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let inline = state.inlineButton {
                        Button(inline.title) { actions.perform(inline, asPrimary: false) }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                }
            }
        case .listening(let app, let elapsed):
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                ListeningLine(line: OnboardingViewState.listeningLine(app: app))
                Text(TryPhase.timerText(elapsed))
                    .haloTextStyle(HaloTokens.Typography.monoTimer)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        case .writing:
            Text("Writing")
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        case .typed(_, _, let hallmark):
            if let hallmark { HallmarkView(text: hallmark) }
        case .hotkeyOff, .notNoticed, .microphoneNeeded:
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                PermissionRow(state: state)
                if !state.guideLines.isEmpty {
                    GuideLinesView(lines: state.guideLines)
                }
            }
        case .copied, .waitingForModel:
            EmptyView()
        }
    }
}

/// "Listening in Notes" with "Listening" in gold, the one listening color (DESIGN.md); the rest in ink.
struct ListeningLine: View {
    static let label = "Listening"

    let line: String
    var style = HaloTokens.Typography.label

    var body: some View {
        let rest = line.hasPrefix(Self.label) ? String(line.dropFirst(Self.label.count)) : ""
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(Self.label)
                .foregroundStyle(HaloTokens.Color.goldInk.color)
            Text(rest)
                .foregroundStyle(HaloTokens.Color.ink.color)
        }
        .haloTextStyle(style)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line)
    }
}
