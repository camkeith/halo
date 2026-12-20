import SwiftUI

extension EnvironmentValues {
    /// The fill of Ask's change and memory cards (`ask-card`). They are `surface` on the main window's `ground`; a
    /// panel that is `surface` itself (Quick Ask) sets the next fill step, `sunken`, so a card keeps its edge without
    /// an outline.
    @Entry public var askCardFill: ColorToken = HaloTokens.Color.surface
}

extension View {
    /// The shape of an Ask card: its fill from `askCardFill`, radius `xl`, no edge at rest, and Increase Contrast's
    /// 1 pt `border-hc` edge.
    func askCardBackground(_ appearance: AskAppearance) -> some View {
        modifier(AskCardBackground(appearance: appearance))
    }
}

private struct AskCardBackground: ViewModifier {
    let appearance: AskAppearance
    @Environment(\.askCardFill) private var fill

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl)
        content
            .background(fill.color, in: shape)
            .overlay {
                if appearance.increaseContrast { shape.strokeBorder(AskAppearance.borderHC.color, lineWidth: 1) }
            }
    }
}
