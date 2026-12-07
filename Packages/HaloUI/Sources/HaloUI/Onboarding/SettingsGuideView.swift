import SwiftUI

/// The Settings guide's content (design.md D7): the written path as numbered lines, the live state ("Waiting for
/// macOS", or "Allowed" with Back to Halo) and Close. The panel that hosts it draws the popover shadow.
public struct SettingsGuideView: View {
    private let title: String
    private let lines: [String]
    private let phase: PermissionPhase
    private let backToHalo: @MainActor () -> Void
    private let close: @MainActor () -> Void

    public init(
        title: String,
        lines: [String],
        phase: PermissionPhase,
        backToHalo: @escaping @MainActor () -> Void,
        close: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.lines = lines
        self.phase = phase
        self.backToHalo = backToHalo
        self.close = close
    }

    /// The live state words: "Allowed" once granted, otherwise "Waiting for macOS".
    nonisolated public static func stateText(_ phase: PermissionPhase) -> String {
        (phase == .granted ? PermissionPhase.granted : .waiting).valueText
    }

    public var body: some View {
        let allowed = phase == .granted
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            GuideLinesView(lines: lines)
            HStack(spacing: HaloTokens.Spacing.sm) {
                StatusGlyph(allowed ? .ready : .pending)
                Text(Self.stateText(phase))
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink.color)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(Self.stateText(phase))
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button("Close") { close() }
                    .buttonStyle(HaloButtonStyle(.plain))
                Spacer(minLength: HaloTokens.Spacing.sm)
                if allowed {
                    Button("Back to Halo") { backToHalo() }
                        .buttonStyle(HaloButtonStyle(.primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
            // The plain button's own padding lines its label up with the text above.
            .padding(.leading, -HaloTokens.Spacing.md)
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(width: HaloTokens.Layout.settingsGuideWidth, alignment: .leading)
        .background(
            HaloTokens.Color.surface.color,
            in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
        )
    }
}

/// The guide panel in its Any app mode (add-dictation design.md D12, D14): the Any app step's phase line, the
/// hallmark after a typed dictation, and Back to Halo, which brings Halo forward from the user's own click. The
/// App's `NSPanel` draws the shadow.
public struct AnywhereGuideView: View {
    private let content: AnywherePanelContent
    private let backToHalo: @MainActor () -> Void

    /// The guide's text column: its width inside the padding.
    private static let column = HaloTokens.Layout.settingsGuideWidth - 2 * HaloTokens.Spacing.xl

    public init(content: AnywherePanelContent, backToHalo: @escaping @MainActor () -> Void) {
        self.content = content
        self.backToHalo = backToHalo
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Group {
                if content.listening {
                    ListeningLine(line: content.line, style: HaloTokens.Typography.headline)
                } else {
                    Text(content.line)
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The line wraps at the guide's 280 pt column, whatever width the hallmark gives the panel.
            .frame(maxWidth: Self.column, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            if let hallmark = content.hallmark {
                // A full hallmark (about 300 pt) is wider than the guide's 280 pt column, so it is set compact. One
                // that also names S1-mini (add-dictation-cleanup D15) is still wider, so it widens the panel instead
                // of running past its edge; the 320 pt width holds for every other phase.
                HallmarkView(text: hallmark, compact: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button(AnywherePanelContent.backToHaloTitle) { backToHalo() }
                    .buttonStyle(HaloButtonStyle(.primary))
            }
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(minWidth: HaloTokens.Layout.settingsGuideWidth, alignment: .leading)
        .background(
            HaloTokens.Color.surface.color,
            in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
        )
    }
}

/// Numbered lines (Martian Mono numerals, SF Pro text). The closing "If Settings shows another page" note is
/// not a step, so it is set apart without a number.
struct GuideLinesView: View {
    static let closingNote = "If Settings shows another page, close any open sheet."

    let lines: [String]

    var body: some View {
        let steps = lines.filter { $0 != Self.closingNote }
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    Text("\(index + 1)")
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(HaloTokens.Color.ink3.color)
                        .frame(width: 14, alignment: .leading)
                    Text(line)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if steps.count < lines.count {
                Text(Self.closingNote)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 22)
            }
        }
    }
}
