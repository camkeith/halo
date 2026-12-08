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

    /// How the composer card is filled (composer spec section 3 and 4.1).
    public enum Fill: Equatable, Sendable {
        /// Halo glass tinted with `surface` at this opacity.
        case glass(tint: Double)
        /// Opaque `surface`, the same shape.
        case solid
    }

    public var composerFill: Fill { reduceTransparency ? .solid : .glass(tint: 0.92) }

    /// The card's edge at rest: `rule`, or `border-hc` (the `border` token's high-contrast value) with Increase
    /// Contrast. Focused: `graphite`, 1 pt, or 2 pt with Increase Contrast.
    public func composerEdge(focused: Bool) -> (token: ColorToken, width: CGFloat) {
        if focused { return (HaloTokens.Color.graphite, increaseContrast ? 2 : 1) }
        return (increaseContrast ? Self.borderHC : HaloTokens.Color.rule, 1)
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
