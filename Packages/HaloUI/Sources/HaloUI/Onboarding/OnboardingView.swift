import HaloCore
import SwiftUI

/// The onboarding window's content (design.md D9): the plate in the leading `plateWidth`, and a column that owns
/// one scroll view painting `ground` under the safe areas, with the actions row pinned below it. Every string
/// comes from the state's computed copy (D13, D14).
public struct OnboardingView: View {
    private let state: OnboardingViewState
    private let actions: OnboardingActions

    public init(state: OnboardingViewState, actions: OnboardingActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        HStack(spacing: 0) {
            PlateView(state: state, actions: actions)
                .frame(width: HaloTokens.Onboarding.plateWidth)
            OnboardingColumn(state: state, actions: actions)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .ignoresSafeArea()
    }
}

private struct OnboardingColumn: View {
    let state: OnboardingViewState
    let actions: OnboardingActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The column's content inset (design.md D9).
    private static let side = HaloTokens.Spacing.xl4
    private static let top: CGFloat = 56
    private static let contentWidth = HaloTokens.Onboarding.windowWidth - HaloTokens.Onboarding.plateWidth - 2 * side

    var body: some View {
        ScrollView {
            // A departing page must neither occupy a second row nor paint over the incoming instructions.
            ZStack(alignment: .topLeading) {
                content
                    .id(state.currentStep)
                    .transition(
                        .asymmetric(
                            insertion: reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 4)),
                            removal: .identity)
                    )
            }
            // The same width with and without a scroll bar that always shows, which stands in the trailing inset.
            .frame(width: Self.contentWidth, alignment: .topLeading)
            .padding(.leading, Self.side)
            .padding(.top, Self.top)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .animation(
                .easeOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
                value: state.currentStep
            )
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if state.currentStep == .welcome {
                    WelcomeLegalLine(openTerms: actions.openTerms, openPrivacy: actions.openPrivacy)
                        .padding(.horizontal, Self.side)
                        .padding(.top, HaloTokens.Spacing.md)
                }
                ActionsRow(state: state, actions: actions)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HaloTokens.Color.ground.color)
        }
        .onChange(of: state.announcement) { _, announcement in
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.headline)
                .haloTextStyle(HaloTokens.Typography.display)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let paragraph = state.paragraph {
                Text(paragraph)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, HaloTokens.Spacing.lg)
            }
            if let doesLine = state.doesLine {
                Text(doesLine)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, HaloTokens.Spacing.md)
            }
            if let caption = state.caption {
                Text(caption)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, HaloTokens.Spacing.sm)
            }
            stepBody
                .padding(.top, HaloTokens.Spacing.lg)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var stepBody: some View {
        switch state.currentStep {
        case .welcome: EmptyView()
        case .microphone: MicrophoneStepBody(state: state, actions: actions)
        case .typing, .hotkey: PermissionStepBody(state: state, actions: actions)
        case .tryIt: TryItStepBody(state: state, actions: actions)
        case .shortcuts:
            if let step = state.shortcuts { ShortcutsStepBody(step: step, actions: actions.shortcuts) }
        case .anywhere: AnywhereStepBody(state: state, actions: actions)
        case .complete:
            CompleteStepBody(
                rows: state.completion, summary: state.shortcutsSummary,
                showKeyboardShortcuts: actions.shortcuts.showKeyboardShortcuts)
        }
    }
}

/// The actions row, pinned below the scrolling content (design.md D9): plain secondary buttons leading, the
/// primary trailing with Return. No step binds Esc, so Esc never skips (D14).
private struct ActionsRow: View {
    let state: OnboardingViewState
    let actions: OnboardingActions

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            ForEach(state.secondaryButtons, id: \.self) { button in
                Button(button.title) { actions.perform(button, asPrimary: false) }
                    .buttonStyle(HaloButtonStyle(.plain, size: .large))
            }
            if state.currentStep == .complete {
                // Pinned here, so it shows however many rows Complete has (add-startup-setting D2).
                Toggle(
                    GeneralSettingsViewState.openAtLoginTitle,
                    isOn: Binding(get: { state.openAtLogin }, set: { actions.setOpenAtLogin($0) })
                )
                .toggleStyle(.checkbox)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .padding(.leading, HaloTokens.Spacing.lg)
            }
            Spacer(minLength: HaloTokens.Spacing.md)
            if let primary = state.primaryButton, let title = state.primaryTitle {
                if primary == .holdToTalk {
                    HoldToTalkButton(
                        title: title, value: state.holdToTalkValue, enabled: state.primaryEnabled,
                        listening: state.isListening, actions: actions)
                } else {
                    Button(title) { actions.perform(primary, asPrimary: true, modelID: state.tryFallback?.id) }
                        .buttonStyle(HaloButtonStyle(.primary, size: .large))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!state.primaryEnabled)
                }
            }
        }
        // The plain buttons' own 16 pt padding lines their labels up with the column's 48 pt inset.
        .padding(.leading, HaloTokens.Spacing.xl3)
        .padding(.trailing, HaloTokens.Spacing.xl4)
        .padding(.top, HaloTokens.Spacing.md)
        .padding(.bottom, HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color)
    }
}

/// Welcome's agreement line, in body style and ink, directly above the actions row (update-legal-terms OD-15).
/// Both document names are links that open inside Halo.
public enum WelcomeLegalCopy {
    /// The store edition asks for no agreement: its Terms are only a link (add-macos-testflight D5).
    public static let linksOnly = "Terms of Service · Privacy Policy"
    public static let full =
        "By clicking Get Started or Download Later, you agree to the Terms of Service, which include binding individual arbitration and a waiver of class actions and jury trials (you can opt out within 30 days), and you acknowledge the Privacy Policy."
}

private struct WelcomeLegalLine: View {
    let openTerms: @MainActor () -> Void
    let openPrivacy: @MainActor () -> Void

    var body: some View {
        Text(LegalAssentText.attributed(HaloEdition.isAppStore ? WelcomeLegalCopy.linksOnly : WelcomeLegalCopy.full))
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .tint(HaloTokens.Color.ink.color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    LegalAssentText.handle(url, openTerms: openTerms, openPrivacy: openPrivacy)
                    return .handled
                })
    }
}

extension OnboardingViewState {
    var isListening: Bool {
        if currentStep == .tryIt, case .listening = tryPhase { return true }
        return false
    }
}
