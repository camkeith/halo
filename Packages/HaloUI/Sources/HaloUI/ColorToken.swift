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
            return Self.srgb(token.value(for: appearance.bestMatch(from: names) ?? .aqua))
        }
    }

    public var color: Color { Color(nsColor: nsColor) }

    /// The token with its High Contrast value when `highContrast` is on, in the light or dark appearance the view
    /// best matches (add-date-picker D13: Increase Contrast is an explicit input, because the High Contrast
    /// appearances resolve to plain aqua and darkAqua). Off, it is `color`.
    public func color(highContrast: Bool) -> Color {
        guard highContrast else { return color }
        let token = self
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return Self.srgb(
                    token.value(for: dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua))
            })
    }

    private static func srgb(_ rgb: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }

    /// The High Contrast value in every appearance: the notch's focus ring and Increase Contrast strokes are
    /// `border-hc` whatever the system setting (improve-notch-island D10, D17).
    public var highContrast: ColorToken {
        ColorToken(light: lightHC ?? light, dark: darkHC ?? dark, lightHC: nil, darkHC: nil)
    }
}

/// A calendar's color, or a fill composited from it (add-calendar-views D5): user data drawn exactly as given, the
/// one color in the calendar that is not a token.
extension BlockRGB {
    var color: Color { Color(red: red, green: green, blue: blue) }
}

extension CalendarSwatch {
    /// The swatch's color for an appearance, for a sidebar or popover swatch.
    public func color(dark isDark: Bool) -> Color { rgb(dark: isDark).color }
}
