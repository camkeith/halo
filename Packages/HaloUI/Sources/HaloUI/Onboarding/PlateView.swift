import AppKit
import SwiftUI

/// The onboarding window's leading plate (design.md D9): Lydite stone with a fixed grain in both appearances,
/// inset 12 pt from the leading and bottom edges and starting 12 pt below the 28 pt titlebar (so the window
/// buttons sit on the ground, clear of its corner), with the xl radius, holding the glossy mark, the step index
/// and the model ledger (D8). While a microphone session shows (the Microphone step's meter, Try it's recording,
/// writing, result or message), the glossy mark crossfades to the bar's live mark (onboarding-live-mark D4).
public struct PlateView: View {
    private let state: OnboardingViewState
    private let actions: OnboardingActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turn: Double
    /// The live mark's model and the input it was last stepped with (onboarding-live-mark D4).
    @State private var mark = FloatingBarModel.hidden
    @State private var markInput: FloatingBarInput.Kind?

    @MainActor private static let glossyMark = HaloBrand.glossyMark
    /// The window's titlebar band, which holds the close and minimize buttons.
    private static let titlebarHeight: CGFloat = 28

    public init(state: OnboardingViewState, actions: OnboardingActions) {
        self.state = state
        self.actions = actions
        // The turn starts upside down and lands upright, so the still mark is the same with or without it.
        _turn = State(initialValue: state.animateTurn ? -180 : 0)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
        let input = OnboardingLiveMark.input(for: state)
        VStack(alignment: .leading, spacing: 0) {
            if state.currentStep == .shortcuts, let step = state.shortcuts {
                // The Shortcuts step's demonstration stands where the mark stands (add-onboarding-shortcuts D6).
                ShortcutsDemoStage(step: step, actions: actions.shortcuts)
                    .padding(.top, HaloTokens.Spacing.xl)
            } else {
                ZStack {
                    if let input {
                        let shown = shownMark(for: input)
                        let verdict = state.currentStep == .microphone ? state.levelVerdict : nil
                        let value = OnboardingLiveMark.accessibilityValue(shown.kind, verdict: verdict)
                        LiveMarkView(model: shown, level: liveLevel, ribbonHeight: HaloBrand.plateMarkRibbonHeight)
                            .frame(width: 96, height: 96)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Halo")
                            .accessibilityValue(value ?? "", isEnabled: value != nil)
                            .transition(.opacity)
                    } else if let glossy = Self.glossyMark {
                        Image(nsImage: glossy)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 96, height: 96)
                            .rotationEffect(.degrees(turn))
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    }
                }
                .frame(width: 96, height: 96)
                .animation(
                    .easeInOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
                    value: input == nil
                )
                .padding(.top, HaloTokens.Spacing.xl)
                .onChange(of: input, initial: true) { _, input in
                    guard let input else {
                        mark = .hidden
                        markInput = nil
                        return
                    }
                    mark = OnboardingLiveMark.step(mark, input: input, reduceMotion: reduceMotion, at: Date()).model
                    markInput = input
                }
                .task(id: input) {
                    guard let input,
                        let after = OnboardingLiveMark.step(mark, input: input, reduceMotion: reduceMotion, at: Date())
                            .recheckAfter
                    else { return }
                    try? await Task.sleep(for: after)
                    guard !Task.isCancelled, markInput == input else { return }
                    // At least the writing delay after finalizing began, so an early wake still shows writing.
                    let due = (mark.finalizingSince ?? Date()).addingTimeInterval(FloatingBarMotion.writingDelay)
                    mark =
                        OnboardingLiveMark.step(mark, input: input, reduceMotion: reduceMotion, at: max(Date(), due))
                        .model
                }
            }
            // The Shortcuts step is a sixth numbered row (add-onboarding-shortcuts D1); these two gaps give back its
            // 24 pt so the plate stays inside the 520 pt window with Welcome's model checklist.
            StepIndexView(state: state)
                .padding(.top, HaloTokens.Spacing.lg)
            Spacer(minLength: HaloTokens.Spacing.sm)
            LedgerView(
                rows: state.ledger, recommendationLine: state.recommendationLine,
                downloadTitle: state.ledgerDownloadTitle, downloadEnabled: state.ledgerDownloadEnabled,
                downloadNotice: state.modelDownloadNotice,
                actions: actions)
        }
        .padding([.horizontal, .bottom], HaloTokens.Spacing.xl2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                // Lydite `surface`, one step above the dark ground, so the plate keeps its edge in dark appearance.
                shape.fill(HaloTokens.Color.surface.color)
                GrainView().clipShape(shape)
            }
        }
        .padding([.leading, .bottom], HaloTokens.Spacing.md)
        .padding(.top, Self.titlebarHeight + HaloTokens.Spacing.md)
        .environment(\.colorScheme, .dark)
        .onAppear {
            guard turn != 0 else { return }
            if reduceMotion {
                turn = 0
            } else {
                withAnimation(.easeInOut(duration: HaloTokens.Motion.turn)) { turn = 0 }
            }
        }
    }

    /// The model the live mark draws. The first frame for a new input is already stepped; `onChange` only stores it.
    private func shownMark(for input: FloatingBarInput.Kind) -> FloatingBarModel {
        guard input != markInput else { return mark }
        return OnboardingLiveMark.step(mark, input: input, reduceMotion: reduceMotion, at: Date()).model
    }

    /// The live level for the mark's display link: the app's capture when it supplies one (D9), else the state's.
    private var liveLevel: @MainActor () -> Double {
        if let level = actions.level { return level }
        var level = state.level
        if state.currentStep == .tryIt, case .listening(let tryLevel, _, _) = state.tryPhase { level = tryLevel }
        return { [level] in level }
    }
}

/// The Shortcuts step's stage (add-onboarding-shortcuts D6): the instructed key's cap with Replay, the floating
/// bar in rehearsal ink (never gold: nothing listens), and the two labels that take ink with the phase they show.
/// The cap, the bar and the labels are one accessibility element; Replay is its own button.
private struct ShortcutsDemoStage: View {
    let step: ShortcutsStepState
    let actions: ShortcutsStepActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var barVisible: Bool { step.bar.kind != .hidden }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            // No stack spacing besides the spacer's: `control` `option` and Replay fill the 220 pt column.
            HStack(spacing: 0) {
                KeyCapGroup(step.stageCaps, isDown: step.stageKeyDown)
                    .accessibilityHidden(true)
                Spacer(minLength: HaloTokens.Spacing.sm)
                Button(action: actions.replay) {
                    Label(ShortcutsStepState.replayTitle, systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
            }
            // An overlay, so the labeled bar (236 pt, wider than the plate's 220 pt column) overhangs the plate's
            // padding by 8 pt a side instead of widening the plate.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: FloatingBarFrame.barHeight)
                .overlay {
                    if barVisible {
                        FloatingBarView(
                            model: step.bar, level: actions.level, pause: {}, hide: {}, rehearsal: true
                        )
                        // The bar's transparent shadow room overhangs the plate's padding, not the stage's rows.
                        .padding(-FloatingBarFrame.shadowMargin)
                        .fixedSize()
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 2)))
                    }
                }
                .animation(
                    .easeOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
                    value: barVisible
                )
                .accessibilityHidden(true)
            HStack(spacing: HaloTokens.Spacing.sm) {
                ForEach(Array(step.stageLabels.enumerated()), id: \.offset) { index, label in
                    if index > 0 { Spacer(minLength: HaloTokens.Spacing.sm) }
                    Text(label.text)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(
                            (step.stageEmphasis == label.emphasis ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color
                        )
                        .animation(
                            .easeOut(
                                duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
                            value: step.stageEmphasis)
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ShortcutsStepState.demoAccessibilityLabel)
    }
}

/// Fine stone grain: fixed-seed specks in `ink` at 3 percent, identical on every draw (DESIGN.md "Onboarding").
private struct GrainView: View {
    var body: some View {
        Canvas { context, size in
            var generator = SplitMix64(seed: 0x4841_4C4F)
            var specks = Path()
            let count = Int(size.width * size.height / 12)
            for _ in 0..<count {
                let x = Double(generator.next() % 10_000) / 10_000 * size.width
                let y = Double(generator.next() % 10_000) / 10_000 * size.height
                let side = generator.next() % 3 == 0 ? 1.5 : 1.0
                specks.addRect(CGRect(x: x, y: y, width: side, height: side))
            }
            context.fill(specks, with: .color(HaloTokens.Color.ink.color.opacity(0.03)))
        }
        .accessibilityHidden(true)
    }
}

/// A small deterministic generator, so the grain never changes between draws or launches.
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// One 24 pt row per numbered step: the numeral in Martian Mono (the success glyph once done, a dash in ink-3
/// once skipped) and the name. The whole index is one accessibility element reading `stepIndexLabel`.
private struct StepIndexView: View {
    let state: OnboardingViewState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(state.numberedSteps, id: \.self) { step in
                let current = step == state.currentStep
                let done = state.isDone(step)
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                    Group {
                        if done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HaloTokens.Color.success.color)
                        } else if state.isSkipped(step) {
                            Image(systemName: "minus")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HaloTokens.Color.ink3.color)
                        } else {
                            Text("\(state.number(of: step) ?? 0)")
                                .haloTextStyle(HaloTokens.Typography.monoMeta)
                                .foregroundStyle((current ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color)
                        }
                    }
                    .frame(width: 14, alignment: .leading)
                    Text(state.name(of: step))
                        .haloTextStyle(current ? HaloTokens.Typography.headline : HaloTokens.Typography.callout)
                        .foregroundStyle(
                            (current ? HaloTokens.Color.ink : done ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3)
                                .color
                        )
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 24)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.stepIndexLabel)
    }
}

/// The model ledger at the bottom of the plate (design.md D8). Not-yet-downloaded models are checkboxes.
/// One button under the list downloads the checked models.
private struct LedgerView: View {
    let rows: [LedgerRow]
    let recommendationLine: String?
    let downloadTitle: String?
    let downloadEnabled: Bool
    let downloadNotice: String?
    let actions: OnboardingActions

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if let recommendationLine {
                Text(recommendationLine)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows) { row in
                LedgerRowView(row: row, actions: actions)
            }
            if let downloadNotice {
                Text(downloadNotice)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let downloadTitle {
                Button(downloadTitle) { actions.downloadModels() }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .disabled(!downloadEnabled)
            }
        }
    }
}

private struct LedgerRowView: View {
    let row: LedgerRow
    let actions: OnboardingActions
    @State private var confirmingRemoval = false

    var body: some View {
        if row.showsCheckbox {
            ModelCheckRow(name: row.name, detail: row.checkDetail ?? row.name, checked: row.checked) {
                actions.toggleModel(row.id)
            }
        } else {
            statusBody
        }
    }

    private var statusBody: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(row.name)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    if let status = row.statusText {
                        Text(status)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.name)
                .accessibilityValue(row.accessibilityValue)
                Spacer(minLength: HaloTokens.Spacing.sm)
                button
            }
            switch row.phase {
            case .ready(let hallmark):
                HallmarkView(text: hallmark, compact: true)
            case .failed(let message):
                Text(message)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            default:
                EmptyView()
            }
            if let progress = row.progress {
                ProgressBar(fraction: progress)
            }
            if let rate = row.rateText {
                Text(rate)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: row.announcement) { _, announcement in
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
        .onChange(of: row.phase) { _, _ in confirmingRemoval = false }
    }

    @ViewBuilder private var button: some View {
        switch row.phase {
        case .failed:
            Button(OnboardingButton.tryAgain.title) { actions.retryModel(row.id) }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        case .ready, .loading:
            removal
        default:
            EmptyView()
        }
    }

    /// A downloaded model shows its state glyph and a remove control. The first click asks once; the second
    /// deletes.
    private var removal: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            if let status = row.removalStatus { StatusGlyph(status) }
            if confirmingRemoval {
                Button("Remove") { actions.removeModel(row.id) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .accessibilityLabel("Confirm remove \(row.name)")
            } else {
                Button {
                    confirmingRemoval = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .help(row.removeHelp)
                .accessibilityLabel("Remove \(row.name)")
            }
        }
    }
}

/// The 2 pt download bar: `sunken` track, `graphite` fill (never gold).
private struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(HaloTokens.Color.sunken.color)
                Rectangle().fill(HaloTokens.Color.graphite.color).frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}
