import SwiftUI

extension EnvironmentValues {
    /// True under Ask's cards (change, memory, source, web source and preview cards) on a panel that is `surface`
    /// itself (Quick Ask). There a card is raised one fill step to `sunken` and drawn with a 1 pt `rule` hairline; on
    /// the main window's `ground` it stays `surface` with no edge. The composer's cards are hosted apart and never see it.
    @Entry public var askCardOnPanel = false
}

extension View {
    /// The shape of an Ask card: its fill, its radius, the panel's hairline, and Increase Contrast's `border-hc` edge
    /// in place of the hairline. `step` (0 to 1) blends toward the hover and focus fill: `sunken` on `ground`, back
    /// to `surface` on a panel, so text on it keeps the resting fill's contrast or more.
    func askCardBackground(
        _ appearance: AskAppearance, radius: CGFloat = HaloTokens.Radius.xl, step: Double = 0, focused: Bool = false
    ) -> some View {
        modifier(AskCardBackground(appearance: appearance, radius: radius, step: step, focused: focused))
    }
}

struct AskCardBackground: ViewModifier {
    let appearance: AskAppearance
    var radius: CGFloat = HaloTokens.Radius.xl
    var step: Double = 0
    var focused = false
    @Environment(\.askCardOnPanel) private var onPanel

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background {
                shape.fill(Self.fill(onPanel: onPanel).color)
                    .overlay(shape.fill(Self.well(onPanel: onPanel).color.opacity(step)))
            }
            .overlay {
                if let edge = Self.edge(onPanel: onPanel, appearance: appearance) {
                    shape.strokeBorder(edge.color, lineWidth: focused && appearance.increaseContrast ? 2 : 1)
                }
            }
    }

    /// The resting fill: `sunken` on a panel, `surface` elsewhere.
    static func fill(onPanel: Bool) -> ColorToken { onPanel ? HaloTokens.Color.sunken : HaloTokens.Color.surface }

    /// The other step: a card's hover and focus fill, and the fill of a well inside a card (a thumbnail or a source
    /// symbol), so a well never matches its card.
    static func well(onPanel: Bool) -> ColorToken { onPanel ? HaloTokens.Color.surface : HaloTokens.Color.sunken }

    /// Increase Contrast's `border-hc` everywhere, else the `rule` hairline on a panel, else none.
    static func edge(onPanel: Bool, appearance: AskAppearance) -> ColorToken? {
        if appearance.increaseContrast { return AskAppearance.borderHC }
        return onPanel ? HaloTokens.Color.rule : nil
    }
}
