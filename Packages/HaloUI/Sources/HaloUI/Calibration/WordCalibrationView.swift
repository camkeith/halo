import SwiftUI

/// The Teach Halo Your Words window (add-word-calibration D2): one fixed size, the step above and its buttons pinned
/// below, so nothing moves between steps. Gold appears only in the live mark while Halo listens.
public struct WordCalibrationView: View {
    public static let size = CGSize(width: 560, height: 460)

    private typealias S = WordCalibrationViewState

    private let state: WordCalibrationViewState
    private let actions: WordCalibrationActions

    @FocusState private var field: Int?

    public init(state: WordCalibrationViewState, actions: WordCalibrationActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                content
                    .padding(.horizontal, HaloTokens.Spacing.xl3)
                    .padding(.top, HaloTokens.Spacing.lg)
                    .padding(.bottom, HaloTokens.Spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack(spacing: HaloTokens.Spacing.sm) { buttons }
                .padding(.horizontal, HaloTokens.Spacing.xl3)
                .padding(.top, HaloTokens.Spacing.md)
                .padding(.bottom, HaloTokens.Spacing.xl2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .onChange(of: state.announcement) { _, words in
            if !words.isEmpty { AccessibilityNotification.Announcement(words).post() }
        }
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch state.screen {
        case .words(let words): wordsStep(words)
        case .read(let read): readStep(read)
        case .review(let review): reviewStep(review)
        case .outcome(let outcome): outcomeStep(outcome)
        case .finish(let finish):
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading(finish.title)
                line(finish.sentence)
            }
        }
    }

    private func wordsStep(_ words: S.Words) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading(S.Words.title)
                line(S.Words.sentence)
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                ForEach(words.fields.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        TextField(
                            "Word \(index + 1)",
                            text: Binding(get: { words.fields[index] }, set: { actions.setField(index, $0) }),
                            prompt: Text(S.Words.prompts[index % S.Words.prompts.count])
                        )
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .focused($field, equals: index)
                        if let message = words.notes[index] { note(message) }
                    }
                }
            }
            .frame(maxWidth: 320, alignment: .leading)
            caption(S.privacyLine)
        }
        .defaultFocus($field, 0)
    }

    private func readStep(_ read: S.Read) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            heading(read.title)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(Self.sentence(read.pieces))
                    .haloTextStyle(HaloTokens.Typography.heading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(HaloTokens.Spacing.lg)
                    .background(
                        HaloTokens.Color.surface.color,
                        in: RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                            .strokeBorder(HaloTokens.Color.border.color, lineWidth: 1)
                    }
                if let progress = read.progress { caption(progress) }
            }
            HStack(spacing: HaloTokens.Spacing.lg) {
                CalibrationMark(stage: read.stage, level: actions.level)
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    switch read.stage {
                    case .blocked(let block):
                        note(block.line, glyph: block.isWait ? .pending : .attention, style: HaloTokens.Typography.body)
                    case .problem: note(read.line, style: HaloTokens.Typography.body)
                    case .ready, .listening, .writing: line(read.line)
                    }
                    if case .blocked(let block) = read.stage, let title = block.actionTitle {
                        Button(title, action: actions.fixBlock)
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                }
            }
            caption(S.privacyLine)
        }
    }

    private func reviewStep(_ review: S.Review) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading(S.Review.title)
                line(review.sentence)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(review.findings) { finding in
                    findingRow(finding)
                    if finding.id != review.findings.last?.id {
                        Rectangle()
                            .fill(HaloTokens.Color.rule.color)
                            .frame(height: 1)
                    }
                }
            }
            .disabled(review.isSaving)
            if review.failed { note(S.Review.failure) }
        }
    }

    /// The word, what was heard, and for a spelling that can be saved a checkbox on the leading edge.
    private func findingRow(_ finding: S.Finding) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Group {
                if finding.canSave {
                    Toggle(
                        finding.checkboxLabel,
                        isOn: Binding(get: { finding.isOn }, set: { actions.setOn(finding.id, $0) })
                    )
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .accessibilityHint([finding.line, finding.risk].compactMap(\.self).joined(separator: " "))
                } else {
                    StatusGlyph(finding.result == .right ? .ready : .info)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Text(finding.word)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Text(finding.line)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let risk = finding.risk { note(risk) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHidden(finding.canSave)
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func outcomeStep(_ outcome: S.Outcome) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading(outcome.title)
                line(outcome.sentence)
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                caption("Halo wrote")
                Text(outcome.wrote)
                    .haloTextStyle(HaloTokens.Typography.readingMachine)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                ForEach(outcome.checked) { checked in
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(checked.isRight ? .ready : .attention)
                        Text("\(checked.word): \(checked.isRight ? "right" : "still wrong")")
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if outcome.offersBoosting {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                    line(S.Outcome.boostingLine)
                    Button(S.Outcome.boostingTitle, action: actions.showBoosting)
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                }
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        switch state.screen {
        case .words(let words):
            Spacer()
            primary(S.Words.continueTitle, enabled: words.canContinue, action: actions.begin)
        case .read(let read):
            if read.isCheck, read.stage != .listening, read.stage != .writing { undo }
            Spacer()
            if read.isCheck, read.stage != .listening {
                Button(S.doneTitle, action: actions.close)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .disabled(read.stage == .writing)
            }
            switch read.stage {
            case .listening:
                Button("Cancel", action: actions.cancelTake)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                primary(S.Read.stopTitle, action: actions.toggleTake)
            case .ready, .problem: primary(S.Read.startTitle, action: actions.toggleTake)
            case .writing, .blocked: primary(S.Read.startTitle, enabled: false, action: actions.toggleTake)
            }
        case .review(let review):
            Button(S.Review.againTitle, action: actions.readAgain)
                .buttonStyle(HaloButtonStyle(.plain))
                .disabled(review.isSaving)
            Spacer()
            primary(review.primaryTitle, enabled: !review.isSaving, action: actions.save)
        case .outcome(let outcome):
            undo
            Spacer()
            if outcome.wrong.isEmpty {
                if outcome.unchecked > 0 {
                    Button(S.doneTitle, action: actions.close)
                        .buttonStyle(HaloButtonStyle(.secondary))
                    primary(outcome.checkMoreTitle, action: actions.checkMore)
                } else {
                    primary(S.doneTitle, action: actions.close)
                }
            } else {
                Button(S.doneTitle, action: actions.close)
                    .buttonStyle(HaloButtonStyle(.secondary))
                primary(S.Outcome.tryTitle, action: actions.tryAnother)
            }
        case .finish(let finish):
            if case .added = finish { undo }
            Spacer()
            primary(S.doneTitle, action: actions.close)
        }
    }

    private var undo: some View {
        Button(S.undoTitle, action: actions.undo)
            .buttonStyle(HaloButtonStyle(.plain))
            .accessibilityHint("Takes back what you saved here.")
    }

    private func primary(_ title: String, enabled: Bool = true, action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(HaloButtonStyle(.primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
    }

    // MARK: Text

    private func heading(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.titleEmpty)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A line that needs attention, with its glyph.
    private func note(
        _ text: String, glyph: HealthStatus = .attention, style: TypeStyle = HaloTokens.Typography.callout
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            StatusGlyph(glyph)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(text)
                .haloTextStyle(style)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The person's words in `ink`, the sentence around them in `ink-2`.
    private static func sentence(_ pieces: [S.Piece]) -> AttributedString {
        pieces.reduce(into: AttributedString()) { text, piece in
            var part = AttributedString(piece.text)
            part.foregroundColor = (piece.isWord ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color
            text += part
        }
    }
}

/// The mark beside a take: live and gold while Halo listens, the writing motion while it works, a neutral
/// microphone otherwise. It steps the floating bar's reducer as onboarding's plate does (onboarding-live-mark D4).
private struct CalibrationMark: View {
    let stage: WordCalibrationViewState.Stage
    let level: @MainActor () -> Double

    private static let size: CGFloat = 64

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mark = FloatingBarModel.hidden
    @State private var markInput: FloatingBarInput.Kind?

    private var input: FloatingBarInput.Kind? {
        switch stage {
        case .listening: .listening(labeled: false)
        case .writing: .finalizing
        case .ready, .blocked, .problem: nil
        }
    }

    var body: some View {
        ZStack {
            if let input {
                let shown = input == markInput ? mark : step(input)
                LiveMarkView(
                    model: shown, level: level, ribbonHeight: PlateView.liveRibbonHeight(for: Self.size)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Halo")
                .accessibilityValue(OnboardingLiveMark.accessibilityValue(shown.kind, verdict: nil) ?? "")
                .transition(.opacity)
            } else {
                // Neutral until Halo listens: a gold mark here would say it already does.
                Image(systemName: "mic")
                    .font(.system(size: 28))
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .animation(
            .easeInOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
            value: input == nil
        )
        .onChange(of: input, initial: true) { _, input in
            if let input { mark = step(input) }
            markInput = input
        }
        .task(id: input) {
            // The held fill turns into the writing streak after the writing delay.
            guard input == .finalizing else { return }
            try? await Task.sleep(for: .seconds(FloatingBarMotion.writingDelay))
            guard !Task.isCancelled, let input, markInput == input else { return }
            let due = (mark.finalizingSince ?? Date()).addingTimeInterval(FloatingBarMotion.writingDelay)
            mark = step(input, at: max(Date(), due))
        }
    }

    private func step(_ input: FloatingBarInput.Kind, at date: Date = Date()) -> FloatingBarModel {
        OnboardingLiveMark.step(mark, input: input, reduceMotion: reduceMotion, at: date).model
    }
}
