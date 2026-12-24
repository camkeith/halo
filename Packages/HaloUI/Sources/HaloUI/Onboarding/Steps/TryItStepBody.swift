import SwiftUI

/// The Try it step's body (design.md D10, D13): the Microphone row when it is missing; nothing more than the
/// copy and Open Sound Settings when no input device is connected; the Globe line with Open Keyboard Settings
/// under it, and the language picker, when idle; the "Listening" label in ink-2 and the timer while capturing (the
/// plate's live mark carries the level, onboarding-live-mark D8); "Writing"; then the words in New York in a
/// selectable practice field and the hallmark.
struct TryItStepBody: View {
    let state: OnboardingViewState
    let actions: OnboardingActions

    var body: some View {
        switch state.tryPhase {
        case .microphoneNeeded:
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                PermissionRow(state: state)
                if !state.guideLines.isEmpty {
                    GuideLinesView(lines: state.guideLines)
                }
            }
        case .noInputDevice, .inputFailed:
            EmptyView()
        case .ready, .waitingForModel, .message:
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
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
                if !state.languages.isEmpty {
                    Picker(
                        "Language",
                        selection: Binding(get: { state.language }, set: { actions.setLanguage($0) })
                    ) {
                        ForEach(state.languages) { language in
                            Text(language.name).tag(language.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
        case .listening(_, let elapsed, let handsFree):
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                    Text("Listening")
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    Text(TryPhase.timerText(elapsed))
                        .haloTextStyle(HaloTokens.Typography.monoTimer)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                if handsFree {
                    Text("Click the button or press Return to stop. Esc cancels.")
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .writing:
            Text("Writing")
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        case .result(let text, let hallmark, let caption, let spoken):
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                Text(text)
                    .haloTextStyle(HaloTokens.Typography.readingMachine)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(HaloTokens.Spacing.md)
                    .background(
                        HaloTokens.Color.surface.color,
                        in: RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                            .strokeBorder(HaloTokens.Color.border.color, lineWidth: 1)
                    }
                // What cleanup started from, so the difference is visible; never gold.
                if let spoken {
                    Text(TryPhase.spokenLine(spoken))
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HallmarkView(text: hallmark)
                if let caption {
                    Text(caption)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The Hold to Talk control (design.md D10, D14): a button whose action, Return and accessibility action toggle
/// a hands-free recording. A mouse press runs `controlDown` and `controlUp` instead of the click (the session
/// tells a hold from a click by its length), and so does Space while the control has focus, ignoring repeats.
/// Esc cancels only while listening. A hands-free recording titles it "Stop"; while it records, its
/// accessibility value is "Recording".
struct HoldToTalkButton: View {
    let title: String
    let value: String?
    let enabled: Bool
    let listening: Bool
    let actions: OnboardingActions

    @State private var pressed = false

    var body: some View {
        Button(title) { actions.toggleRecording() }
            .buttonStyle(HaloButtonStyle(.primary, size: .large, forcePressed: pressed))
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        actions.controlDown()
                    }
                    .onEnded { _ in
                        pressed = false
                        actions.controlUp()
                    },
                including: enabled ? .all : .subviews
            )
            // A disabled control takes no focus, so it shows no focus ring.
            .focusable(enabled)
            .onKeyPress(.space, phases: [.down, .repeat, .up]) { press in
                guard enabled else { return .ignored }
                switch press.phase {
                case .down: actions.controlDown()
                case .up: actions.controlUp()
                default: break
                }
                return .handled
            }
            .onKeyPress(.escape) {
                guard listening else { return .ignored }
                actions.cancelRecording()
                return .handled
            }
            .accessibilityValue(value ?? "")
            .accessibilityAction(.default) { actions.toggleRecording() }
    }
}
