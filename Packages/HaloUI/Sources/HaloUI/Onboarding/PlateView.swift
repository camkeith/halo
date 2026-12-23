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
    /// The step index's and the ledger's natural heights, measured each layout.
    @State private var indexHeight: CGFloat = 0
    @State private var ledgerHeight: CGFloat = 0
    /// Set shortly after the plate appears, so the window opens at its size with no motion.
    @State private var settled = false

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
        // A tall ledger (three ready models, or a failed check with its sentence and buttons) takes the room of a
        // smaller mark rather than pushing the plate past the window (add-model-self-test D15 review). A check
        // result can change the ledger mid-step, so the mark and the step index move with the snap motion, or
        // cross-fade under Reduce Motion, never jump. The compact size applies to the glossy and the live mark alike.
        // The reader takes the plate's proposed height, which a tall ledger cannot grow (the window is a fixed size).
        let motion = reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.snap
        GeometryReader { proxy in
            let compact = Self.isCompact(available: proxy.size.height, index: indexHeight, ledger: ledgerHeight)
            Group {
                if reduceMotion {
                    content(compact: compact, input: input).id(compact).transition(.opacity)
                } else {
                    content(compact: compact, input: input)
                }
            }
            .animation(settled ? .easeInOut(duration: motion) : nil, value: compact)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // The live mark is stepped here, outside the compact content, so a size change never re-steps it.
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
        .padding([.horizontal, .bottom], HaloTokens.Spacing.xl2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            settled = true
        }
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

extension PlateView {
    /// The full mark's size, and the smaller one a tall ledger takes the room of.
    nonisolated static let fullMark: CGFloat = 96
    nonisolated static let compactMark: CGFloat = 64

    /// The live mark's ribbon in a mark frame of `size`, keeping the full plate's ribbon-to-frame proportion.
    nonisolated static func liveRibbonHeight(for size: CGFloat) -> CGFloat {
        HaloBrand.plateMarkRibbonHeight * size / fullMark
    }

    /// Whether the full mark, its gaps, the step index and the ledger at its natural height overflow the plate.
    nonisolated static func isCompact(available: CGFloat, index: CGFloat, ledger: CGFloat) -> Bool {
        guard available > 0, ledger > 0 else { return false }
        let full =
            HaloTokens.Spacing.xl + fullMark + HaloTokens.Spacing.lg + index + HaloTokens.Spacing.sm + ledger
        return full > available
    }

    /// The mark (live during a microphone session, else glossy) or the Shortcuts step's demonstration, the step
    /// index and the ledger; compact uses the smaller mark and gaps.
    private func content(compact: Bool, input: FloatingBarInput.Kind?) -> some View {
        let size = compact ? Self.compactMark : Self.fullMark
        let markTop = compact ? HaloTokens.Spacing.lg : HaloTokens.Spacing.xl
        // The Shortcuts step is a sixth numbered row (add-onboarding-shortcuts D1); this gap and the one above the
        // ledger give back its 24 pt so the plate stays inside the 520 pt window with Welcome's model checklist.
        let stepsTop = compact ? HaloTokens.Spacing.sm : HaloTokens.Spacing.lg
        return VStack(alignment: .leading, spacing: 0) {
            if state.currentStep == .shortcuts, let step = state.shortcuts {
                // The Shortcuts step's demonstration stands where the mark stands (add-onboarding-shortcuts D6).
                ShortcutsDemoStage(step: step, actions: actions.shortcuts)
                    .padding(.top, markTop)
            } else {
                ZStack {
                    if let input {
                        let shown = shownMark(for: input)
                        let verdict = state.currentStep == .microphone ? state.levelVerdict : nil
                        let value = OnboardingLiveMark.accessibilityValue(shown.kind, verdict: verdict)
                        LiveMarkView(model: shown, level: liveLevel, ribbonHeight: Self.liveRibbonHeight(for: size))
                            .frame(width: size, height: size)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Halo")
                            .accessibilityValue(value ?? "", isEnabled: value != nil)
                            .transition(.opacity)
                    } else if let glossy = Self.glossyMark {
                        Image(nsImage: glossy)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: size, height: size)
                            .rotationEffect(.degrees(turn))
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    }
                }
                .frame(width: size, height: size)
                .animation(
                    .easeInOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
                    value: input == nil
                )
                .padding(.top, markTop)
            }
            StepIndexView(state: state)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    indexHeight = $0
                }
                .padding(.top, stepsTop)
            Spacer(minLength: HaloTokens.Spacing.sm)
            LedgerView(
                rows: state.plateLedger, recommendationLine: state.recommendationLine,
                downloadTitle: state.ledgerDownloadTitle, downloadEnabled: state.ledgerDownloadEnabled,
                downloadNotice: state.modelDownloadNotice,
                actions: actions
            )
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                ledgerHeight = $0
            }
        }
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
/// The onboarding plate and the meeting set-up plate share it.
struct GrainView: View {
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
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
    /// The phase before the current one, so a check keeps the row's previous look for its first 300 ms.
    @State private var previousPhase: LedgerRow.Phase?

    var body: some View {
        Group {
            if row.showsCheckbox {
                ModelCheckRow(name: row.name, detail: row.checkDetail ?? row.name, checked: row.checked) {
                    actions.toggleModel(row.id)
                }
            } else if let since = row.checkingSince {
                CheckTimeline(since: since) { elapsed in
                    statusBody(shown(elapsed: elapsed), elapsed: elapsed)
                }
            } else {
                statusBody(row, elapsed: nil)
            }
        }
        .onChange(of: row.announcement) { _, announcement in
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
        .onChange(of: row.phase) { old, _ in
            confirmingRemoval = false
            previousPhase = old
        }
    }

    /// The row as drawn: during a check's first 300 ms, the previous phase's look (add-model-self-test D8).
    private func shown(elapsed: TimeInterval) -> LedgerRow {
        guard case .checking = row.phase, !ModelCheckCopy.showsTrack(elapsed: elapsed), let previousPhase else {
            return row
        }
        var previous = row
        previous.phase = previousPhase
        return previous
    }

    /// `elapsed` is the seconds since the row's check (or its fallback's) began, nil when none runs.
    private func statusBody(_ row: LedgerRow, elapsed: TimeInterval?) -> some View {
        let checking = elapsed.map(ModelCheckCopy.showsTrack(elapsed:)) == true && row.checkingSince != nil
        let timer = elapsed.flatMap { ModelCheckCopy.showsTimer(elapsed: $0) ? LedgerRow.duration($0) : nil }
        let checkStatus = checking ? (timer.map { "checking · \($0)" } ?? "checking") : nil
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(row.name)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    if let status = row.statusText ?? checkStatus {
                        Text(status)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .monospacedDigit()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.name)
                .accessibilityValue(row.accessibilityValue)
                Spacer(minLength: HaloTokens.Spacing.sm)
                button(row)
            }
            switch row.phase {
            case .ready(let hallmark):
                // HallmarkView stamps in as it appears, which is when the row arrives from its check.
                HallmarkView(text: hallmark, compact: true)
            case .failed(let message):
                sentence(message)
            case .checkFailed(let message, _, _):
                sentence(message)
            default:
                EmptyView()
            }
            if case .checkQueued = row.phase {
                ProgressBar(fraction: 0)
            } else if checking {
                CheckTrack()
            }
            if let title = row.fallbackTitle {
                Button(title) { actions.useFallback(row.id) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .help(ModelCheckCopy.fallbackHelp(title) ?? "")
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
        .help(row.help ?? "")
    }

    /// A failure sentence in SF Pro caption; a trailing measured time ("· 0.31 s") is set in Martian Mono.
    private func sentence(_ message: String) -> some View {
        let (words, figure) = ModelCheckCopy.splitFigure(message)
        let mono = HaloFonts.font(HaloTokens.Typography.monoMeta)
        let text = figure.map { Text("\(words)\(Text(ModelCheckCopy.figureTail($0)).font(mono))") } ?? Text(words)
        return
            text
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func button(_ row: LedgerRow) -> some View {
        switch row.control {
        case .tryAgain:
            Button(OnboardingButton.tryAgain.title) { actions.retryModel(row.id) }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        case .checkAgain:
            Button(ModelCheckCopy.checkAgainTitle) { actions.checkModelAgain(row.id) }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        case .remove(let status):
            removal(status)
        case .none:
            EmptyView()
        }
    }

    /// A downloaded model shows its state glyph and a remove control. The first click asks once; the second
    /// deletes.
    private func removal(_ status: HealthStatus) -> some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            StatusGlyph(status)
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

/// The 2 pt download bar: `sunken` track, `graphite` fill (never gold). `CheckTrack` draws its track with it.
struct ProgressBar: View {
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
