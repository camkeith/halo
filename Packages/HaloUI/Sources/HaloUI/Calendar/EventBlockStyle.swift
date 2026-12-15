import AppKit

/// An sRGB color as three channels from 0 to 1. A calendar's color is user data (L11): shown as given on stripes,
/// tints and swatches only.
public struct BlockRGB: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// A token's value for an appearance.
    public init(_ token: ColorToken, _ appearance: BlockAppearance) {
        let rgb = token.value(for: appearance.name)
        self.init(
            red: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255)
    }

    /// `self` over `base` at `alpha`.
    public func over(_ base: BlockRGB, alpha: Double) -> BlockRGB {
        BlockRGB(
            red: base.red + (red - base.red) * alpha, green: base.green + (green - base.green) * alpha,
            blue: base.blue + (blue - base.blue) * alpha)
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The summed difference of the three channels: how far apart two fills are, hue included.
    public func distance(to other: BlockRGB) -> Double {
        abs(red - other.red) + abs(green - other.green) + abs(blue - other.blue)
    }

    /// WCAG contrast ratio, 1 to 21.
    public func contrast(with other: BlockRGB) -> Double {
        let (light, dark) = luminance > other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (light + 0.05) / (dark + 0.05)
    }
}

/// The four appearances a block is checked in.
public enum BlockAppearance: CaseIterable, Sendable, Hashable {
    case light, dark, lightIncreasedContrast, darkIncreasedContrast

    public var isDark: Bool { self == .dark || self == .darkIncreasedContrast }

    var name: NSAppearance.Name {
        switch self {
        case .light: .aqua
        case .dark: .darkAqua
        case .lightIncreasedContrast: .accessibilityHighContrastAqua
        case .darkIncreasedContrast: .accessibilityHighContrastDarkAqua
        }
    }
}

/// How strong a block's tint is: one step up when selected, half when past (CD 2.3).
public enum BlockTintLevel: Sendable, Hashable, CaseIterable {
    case past, pastSelected, normal, selected

    /// The tint's target opacity over `ground` before the contrast clamp: 14 percent in light and 22 in dark, a step
    /// of 8 up when selected, half when past.
    public func target(dark: Bool) -> Double {
        switch self {
        case .past: dark ? 0.11 : 0.07
        case .pastSelected: dark ? 0.19 : 0.15
        case .normal: dark ? 0.22 : 0.14
        case .selected: dark ? 0.30 : 0.22
        }
    }
}

/// A block's tint for one calendar color, appearance and level (D5): the color over `ground` at the level's opacity,
/// lowered until ink and ink-2 both measure at least 4.5:1 on it, with and without the hover step.
public struct EventBlockStyle: Equatable, Sendable {
    public static var minimumContrast: Double { 4.5 }
    /// The hover step: `sunken` over the tint at 40 percent.
    public static var hoverOpacity: Double { 0.4 }

    /// The stripe: the calendar's color as given.
    public let stripe: BlockRGB
    /// The tint's opacity after the clamp.
    public let opacity: Double
    /// The tint composited over `ground`.
    public let fill: BlockRGB
    /// The fill with the hover step.
    public let hoverFill: BlockRGB

    public init(color: BlockRGB, appearance: BlockAppearance, level: BlockTintLevel = .normal) {
        let ground = BlockRGB(HaloTokens.Color.ground, appearance)
        let sunken = BlockRGB(HaloTokens.Color.sunken, appearance)
        let inks = [HaloTokens.Color.ink, HaloTokens.Color.ink2].map { BlockRGB($0, appearance) }
        func readable(_ fill: BlockRGB) -> Bool {
            inks.allSatisfy { $0.contrast(with: fill) >= Self.minimumContrast }
        }
        var opacity = level.target(dark: appearance.isDark)
        while opacity > 0 {
            let fill = color.over(ground, alpha: opacity)
            if readable(fill), readable(sunken.over(fill, alpha: Self.hoverOpacity)) { break }
            opacity = max(0, opacity - 0.005)
        }
        stripe = color
        self.opacity = opacity
        fill = color.over(ground, alpha: opacity)
        hoverFill = sunken.over(fill, alpha: Self.hoverOpacity)
    }
}
