import SwiftUI

/// The Shortcuts step's column (add-onboarding-shortcuts D3, D5, D7, D8, D15): the four key cards in a 2 by 2 grid,
/// the key conflict with its fix while one applies, and the practice list. The demonstration plays on the plate
/// (D6). No gold: nothing here listens.
struct ShortcutsStepBody: View {
    let step: ShortcutsStepState
    let actions: ShortcutsStepActions

    /// The first practice row with a chord conflict; its sentence can sit below the window's fold (D15).
    private var conflictRow: String? { step.rows.first { $0.conflict != nil }?.id }

    var body: some View {
        // Reads the column's scroll view, so a conflict below the fold scrolls into sight when it appears.
        ScrollViewReader { proxy in
            column
                .onAppear { reveal(conflictRow, proxy) }
                .onChange(of: conflictRow) { _, row in reveal(row, proxy) }
        }
    }

    private func reveal(_ row: String?, _ proxy: ScrollViewProxy) {
        guard let row else { return }
        // After this layout pass, when the row has its frame in the scroll view.
        Task { @MainActor in proxy.scrollTo(row, anchor: .bottom) }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Grid(horizontalSpacing: HaloTokens.Spacing.sm, verticalSpacing: HaloTokens.Spacing.sm) {
                let cards = step.cards
                ForEach(0..<(cards.count + 1) / 2, id: \.self) { line in
                    GridRow {
                        ForEach(cards[(line * 2)..<min(line * 2 + 2, cards.count)]) { card in
                            KeyCard(card: card) { actions.chooseKey(card.key) }
                        }
                    }
                }
            }
            if let line = step.keyConflictLine {
                KeyConflictBlock(
                    line: line, guideLines: step.keyConflictGuideLines, offersGlobeFix: step.offersGlobeFix,
                    offersControlOptionFix: step.offersControlOptionFix, actions: actions)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(step.rows) { row in
                    PracticeRowView(row: row, actions: actions)
                }
            }
        }
        .onChange(of: step.practiced) { old, new in
            for row in step.rows where new.contains(row.id) && !old.contains(row.id) {
                AccessibilityNotification.Announcement(row.practicedAnnouncement).post()
            }
        }
    }
}

/// One dictation key: its caps, lit while the key is down, and its name. Clicking it (or Space while it has focus)
/// makes it the dictation key. Selection is neutral: the selection fill and an ink outline, never gold.
private struct KeyCard: View {
    let card: ShortcutsStepState.Card
    let choose: @MainActor () -> Void

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
    }

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    KeyCapGroup(card.caps, isDown: card.down)
                    Spacer(minLength: 0)
                    if card.selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HaloTokens.Color.ink.color)
                    }
                }
                Text(card.key.pickerTitle)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle((card.selected ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
                    .lineLimit(1)
            }
            .padding(.horizontal, HaloTokens.Spacing.md)
            .padding(.vertical, HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(shape.fill((card.selected ? HaloTokens.Color.selection : HaloTokens.Color.surface).color))
            .overlay(
                shape.strokeBorder(
                    (card.selected ? HaloTokens.Color.ink : HaloTokens.Color.border).color,
                    lineWidth: card.selected ? 1.5 : 1)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.name)
        .accessibilityAddTraits(card.selected ? .isSelected : [])
    }
}

/// The Globe key or VoiceOver conflict (D7 rules 1 and 2): the sentence, the written path, and for the Globe key
/// Open Keyboard Settings and Use Control and Option.
private struct KeyConflictBlock: View {
    let line: String
    let guideLines: [String]
    let offersGlobeFix: Bool
    let offersControlOptionFix: Bool
    let actions: ShortcutsStepActions

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                StatusGlyph(.attention)
                Text(line)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if !guideLines.isEmpty {
                GuideLinesView(lines: guideLines)
            }
            if offersGlobeFix {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    if offersControlOptionFix {
                        Button(ShortcutsStepState.useControlOptionTitle) { actions.useControlOption() }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                    Button(OnboardingButton.openKeyboardSettings.title) { actions.openKeyboardSettings() }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                }
            }
        }
    }
}

/// One shortcut to practice (D5, D8): the practiced glyph, the label with its condition under it, the caps (or the
/// recorder while it edits), and Change for a recorded chord; a conflict adds its sentence and path below.
private struct PracticeRowView: View {
    let row: ShortcutsStepState.PracticeRow
    let actions: ShortcutsStepActions

    /// Change's slot, kept on every row so the caps line up.
    private static let changeWidth: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(spacing: 0) {
                Image(systemName: row.practiced ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle((row.practiced ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color)
                    .frame(width: 16, height: 16)
                    .padding(.trailing, HaloTokens.Spacing.sm)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.label)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(1)
                    if let condition = row.condition {
                        Text(condition)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle((row.emphasized ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color)
                            .lineLimit(1)
                            .animation(.easeOut(duration: HaloTokens.Motion.quick), value: row.emphasized)
                    }
                }
                .fixedSize()
                Spacer(minLength: HaloTokens.Spacing.sm)
                trailing
                ZStack(alignment: .trailing) {
                    if row.changeable, !row.recording {
                        Button(ShortcutsStepState.changeTitle) { actions.change(row.id) }
                            .buttonStyle(HaloButtonStyle(.plain, size: .small))
                            .fixedSize()
                            .accessibilityLabel("Change \(row.label)")
                    }
                }
                .frame(width: Self.changeWidth, alignment: .trailing)
            }
            .frame(minHeight: 30)
            .padding(.vertical, HaloTokens.Spacing.xxs)
            .accessibilityElement(children: .contain)
            if let conflict = row.conflict {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(.attention)
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        Text(conflict.line)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        if let guide = conflict.guideLine {
                            Text(guide)
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, HaloTokens.Spacing.xl2)
                .padding(.bottom, HaloTokens.Spacing.xs)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if row.recording {
            actions.recorder(row.id)
        } else if row.notSet {
            Text(ShortcutSheet.notSetText)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink3.color)
                .accessibilityLabel("\(row.label), \(ShortcutSheet.notSetText)")
        } else {
            KeyCapGroup(row.caps, isDown: row.down)
                .accessibilityLabel(accessibilityText)
        }
    }

    private var accessibilityText: String {
        var parts = [row.label]
        if let condition = row.condition { parts.append(condition) }
        parts.append(KeyCap.accessibilityLabel(row.caps))
        if row.practiced { parts.append("Practiced") }
        return parts.joined(separator: ", ")
    }
}
