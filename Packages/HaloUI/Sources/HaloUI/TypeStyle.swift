import SwiftUI

/// One Touchstone type style. Values come from the generated `HaloTokens.Typography`.
public struct TypeStyle: Sendable, Equatable {
    public let face: Face
    public let size: CGFloat
    public let lineHeight: CGFloat
    /// System faces (`sfPro`, `newYork`), from `weight` in tokens.json.
    public let weight: Font.Weight?
    /// Bundled faces, variation axis.
    public let wght: CGFloat?
    /// Bundled faces, variation axis.
    public let wdth: CGFloat?
    /// In em; points = tracking * size.
    public let tracking: CGFloat?
    public let textStyle: Font.TextStyle?
}
