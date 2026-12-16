import SwiftUI

/// The Complete step's rows (design.md D13): each permission's state, each model's hallmark or state, and the
/// fastest test. The shortcuts row is the "Your shortcuts" block (add-onboarding-shortcuts D9): the hold (or tap)
/// caps with the listener's status and the lock caps, then Keyboard Shortcuts.
struct CompleteStepBody: View {
    let rows: [CompletionRow]
    var summary: ShortcutsSummary?
    var showKeyboardShortcuts: @MainActor () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            ForEach(rows) { row in
                if case .shortcuts = row.kind, let summary {
                    ShortcutsSummaryView(summary: summary, showKeyboardShortcuts: showKeyboardShortcuts)
                } else {
                    rowView(row)
                }
            }
        }
    }

    private func rowView(_ row: CompletionRow) -> some View {
        HStack(spacing: HaloTokens.Spacing.md) {
            Text(row.name)
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .frame(width: 112, alignment: .leading)
            switch row.kind {
            case .status(let status), .shortcuts(let status):
                HStack(spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(status)
                    Text(row.value)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            case .hallmark:
                HallmarkView(text: row.value)
            case .figure:
                Text(row.value)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink.color)
            }
        }
        .frame(minHeight: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.name)
        .accessibilityValue(row.value)
    }
}

/// Complete's "Your shortcuts" block: one line of cells (caps over a label, the hold cell with the listener's
/// status glyph and words) with the Keyboard Shortcuts button at its end, or under it when the caps are wide.
private struct ShortcutsSummaryView: View {
    let summary: ShortcutsSummary
    let showKeyboardShortcuts: @MainActor () -> Void

    var body: some View {
        // Keyboard Shortcuts trails the cells on their line when it fits (Fn), which keeps Complete inside the
        // window with a third model row (D15); wider caps put it on its own line.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: HaloTokens.Spacing.md) {
                cells(spacing: HaloTokens.Spacing.lg)
                Spacer(minLength: 0)
                button
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                cells(spacing: HaloTokens.Spacing.xl2)
                button.padding(.top, HaloTokens.Spacing.xxs)
            }
        }
    }

    private var button: some View {
        Button(ShortcutsStepState.keyboardShortcutsTitle, action: showKeyboardShortcuts)
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            .fixedSize()
    }

    private func cells(spacing: CGFloat) -> some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(summary.cells) { cell in
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    KeyCapGroup(cell.caps)
                    HStack(spacing: HaloTokens.Spacing.xs) {
                        Text(cell.label)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                        if let status = cell.status, let text = cell.statusText {
                            StatusGlyph(status)
                            Text(text)
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShortcutsSummary.title)
        .accessibilityValue(summary.accessibilityLabel)
    }
}
