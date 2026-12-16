import AppKit
import SwiftUI

/// The accessibility display settings Ask draws with, as inputs (add-ask D11, D21), so fixtures and tests render
/// Increase Contrast and Reduce Transparency without changing the Mac's settings.
public struct AskAppearance: Equatable, Sendable {
    public var increaseContrast: Bool
    public var reduceTransparency: Bool
    public var reduceMotion: Bool

    public init(increaseContrast: Bool = false, reduceTransparency: Bool = false, reduceMotion: Bool = false) {
        self.increaseContrast = increaseContrast
        self.reduceTransparency = reduceTransparency
        self.reduceMotion = reduceMotion
    }

    /// The Mac's current settings.
    @MainActor public static var system: AskAppearance {
        let workspace = NSWorkspace.shared
        return AskAppearance(
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion
        )
    }

    /// The card has no edge: its fill is the container and the caret shows focus (D41). Increase Contrast draws
    /// `border-hc` (the `border` token's high-contrast value) at rest and 2 pt `graphite` while focused.
    public func composerEdge(focused: Bool) -> (token: ColorToken, width: CGFloat)? {
        guard increaseContrast else { return nil }
        return focused ? (HaloTokens.Color.graphite, 2) : (Self.borderHC, 1)
    }

    /// `border-hc`: the `border` token as Increase Contrast draws it, in either appearance.
    static let borderHC = ColorToken(
        light: HaloTokens.Color.border.lightHC ?? HaloTokens.Color.border.light,
        dark: HaloTokens.Color.border.darkHC ?? HaloTokens.Color.border.dark,
        lightHC: nil,
        darkHC: nil
    )

    /// Height and fade changes, or none with Reduce Motion.
    func animation(_ duration: Double) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: duration)
    }
}
