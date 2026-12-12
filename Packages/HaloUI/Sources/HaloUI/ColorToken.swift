import AppKit
import SwiftUI

/// One color token: sRGB `0xrrggbb` values per appearance. The only hand-written file that
/// builds a color from components (design.md D7, D11 guard 3).
public struct ColorToken: Sendable, Equatable {
    public let light: UInt32
    public let dark: UInt32
    public let lightHC: UInt32?
    public let darkHC: UInt32?

    /// The value for an appearance; high contrast falls back to the plain value.
    public func value(for name: NSAppearance.Name) -> UInt32 {
        switch name {
        case .darkAqua: dark
        case .accessibilityHighContrastAqua: lightHC ?? light
        case .accessibilityHighContrastDarkAqua: darkHC ?? dark
        default: light
        }
    }

    public var nsColor: NSColor {
        let token = self
        return NSColor(name: nil) { appearance in
            let names: [NSAppearance.Name] = [
                .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            ]
            let rgb = token.value(for: appearance.bestMatch(from: names) ?? .aqua)
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                green: CGFloat((rgb >> 8) & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255,
                alpha: 1
            )
        }
    }

    public var color: Color { Color(nsColor: nsColor) }

    /// The High Contrast value in every appearance: the notch's focus ring and Increase Contrast strokes are
    /// `border-hc` whatever the system setting (improve-notch-island D10, D17).
    public var highContrast: ColorToken {
        ColorToken(light: lightHC ?? light, dark: darkHC ?? dark, lightHC: nil, darkHC: nil)
    }
}
