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
