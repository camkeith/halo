import HaloCore
import SwiftUI

/// The card under an answer for one call to a connected tool (add-agent-tools D11, D14): the server, its address, that
/// the call leaves the Mac, and every argument. While it waits it has the owner's buttons, and none of them answers to
/// a default key, so a Return meant for the composer allows nothing.
public struct AskSendCardView: View {
    let card: MCPSendCard
    let appearance: AskAppearance
    let perform: (MCPSendCard.Action) -> Void
    /// The names of the long arguments that are shown whole.
    @State private var whole: Set<String>

    public init(
        card: MCPSendCard, appearance: AskAppearance, whole: Set<String> = [],
        perform: @escaping (MCPSendCard.Action) -> Void
    ) {
        self.card = card
        self.appearance = appearance
        self.perform = perform
        _whole = State(initialValue: whole)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Image(systemName: card.kind == .program ? "terminal" : "paperplane")
                    .foregroundStyle(HaloTokens.Color.ink2.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(verbatim: card.sentence).haloTextStyle(HaloTokens.Typography.body)
                    if let leaves = card.leaves { Text(leaves).haloTextStyle(HaloTokens.Typography.headline) }
                    Text(verbatim: card.shownAddress).haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(HaloTokens.Color.ink2.color).textSelection(.enabled)
                }
                .foregroundStyle(HaloTokens.Color.ink.color).fixedSize(horizontal: false, vertical: true)
            }
            if card.arguments.isEmpty {
                line("It sends no arguments.")
            } else {
                ForEach(card.arguments, id: \.name) { argument($0) }
            }
            if let status = card.status { line(status) }
            if let problem = card.problem { line(problem) }
            if card.leftOut > 0 {
                line(
                    "\(card.leftOut) \(card.leftOut == 1 ? "part" : "parts") of the answer had no text and were left out."
                )
            }
            if !card.buttons.isEmpty {
                HStack(spacing: HaloTokens.Spacing.xs) {
                    ForEach(card.buttons, id: \.self) { action in
                        Button(action.rawValue) { perform(action) }
                            .askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus()
                    }
                }
                // The labels, not their hover fills, align with the text above.
                .padding(.leading, -HaloTokens.Spacing.sm)
            }
        }
        .padding(HaloTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
        .accessibilityElement(children: .contain).accessibilityLabel(card.accessibilityLabel)
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text).haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color).fixedSize(horizontal: false, vertical: true)
    }

    private func argument(_ argument: MCPSendCard.Argument) -> some View {
        let isWhole = whole.contains(argument.name)
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            line(argument.shownName)
            Text(verbatim: argument.shown(all: isWhole)).haloTextStyle(HaloTokens.Typography.monoCode)
                .foregroundStyle(HaloTokens.Color.ink.color).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if argument.isLong, !isWhole {
                Button("Show All (\(argument.hiddenCharacters) more characters)") { whole.insert(argument.name) }
                    .askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus()
                    .padding(.leading, -HaloTokens.Spacing.sm)
            }
        }
    }
}
