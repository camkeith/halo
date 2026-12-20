import SwiftUI

extension EnvironmentValues {
    /// True under Ask's cards (change and memory, `ask-card`) on a panel that is `surface` itself (Quick Ask). There a
    /// card is raised one fill step to `sunken` and drawn with a 1 pt `rule` hairline; on the main window's `ground`
    /// it stays `surface` with no edge.
    @Entry public var askCardOnPanel = false
}

extension View {
    /// The shape of an Ask card: its fill, radius `xl`, the panel's hairline, and Increase Contrast's 1 pt
    /// `border-hc` edge in place of the hairline.
    func askCardBackground(_ appearance: AskAppearance) -> some View {
        modifier(AskCardBackground(appearance: appearance))
    }
}

struct AskCardBackground: ViewModifier {
    let appearance: AskAppearance
    @Environment(\.askCardOnPanel) private var onPanel

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl)
        content
            .background((onPanel ? HaloTokens.Color.sunken : HaloTokens.Color.surface).color, in: shape)
            .overlay {
                if let edge = AskCardBackground.edge(onPanel: onPanel, appearance: appearance) {
                    shape.strokeBorder(edge.color, lineWidth: 1)
                }
            }
    }

    /// Increase Contrast's `border-hc` everywhere, else the `rule` hairline on a panel, else none.
    static func edge(onPanel: Bool, appearance: AskAppearance) -> ColorToken? {
        if appearance.increaseContrast { return AskAppearance.borderHC }
        return onPanel ? HaloTokens.Color.rule : nil
    }
}
