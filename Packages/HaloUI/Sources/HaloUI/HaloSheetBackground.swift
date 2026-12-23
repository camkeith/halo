import SwiftUI

extension View {
    /// DESIGN.md `sheet`: a raised `surface` fill and a 1pt hairline inside the sheet's own edge (`border` under
    /// Increase Contrast), so the sheet does not read as text over a page of the same ground. Both are the sheet
    /// window's own, edge to edge, so apply it last, outside the content's padding and frame.
    public func haloSheetBackground() -> some View { modifier(HaloSheetBackground()) }
}

struct HaloSheetBackground: ViewModifier {
    static let fill = HaloTokens.Color.surface

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(Self.fill.color, ignoresSafeAreaEdges: .all)
            .overlay {
                // 2pt on the window's concentric edge, and the window clips its outer half.
                ConcentricRectangle()
                    .stroke(Self.edgeColor(contrast).color, lineWidth: 2)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    static func edgeColor(_ contrast: ColorSchemeContrast) -> ColorToken {
        contrast == .increased ? HaloTokens.Color.border : HaloTokens.Color.rule
    }
}
