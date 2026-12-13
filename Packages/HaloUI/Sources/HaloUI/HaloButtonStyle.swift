import SwiftUI

/// Touchstone buttons (DESIGN.md "Controls"): rectangular with the md radius, never a pill and never gold.
/// Primary is graphite with an on-graphite label, secondary is surface with a border, destructive uses that surface with an error label, and plain is the ink label only.
/// Focus uses the system ring, which takes the graphite accent color.
public struct HaloButtonStyle: ButtonStyle {
    public enum Role: Sendable {
        case primary, secondary, destructive, plain
    }

    /// Heights 22, 28 and 36 points; large is for onboarding (DESIGN.md "Persuade").
    public enum Size: Sendable {
        case small, regular, large
    }

    private let role: Role
    private let size: Size
    private let forcePressed: Bool

    /// `forcePressed` shows the pressed state for a control whose press is tracked outside the button's own
    /// click handling (the Hold to Talk control).
    public init(_ role: Role, size: Size = .regular, forcePressed: Bool = false) {
        self.role = role
        self.size = size
        self.forcePressed = forcePressed
    }

    public func makeBody(configuration: Configuration) -> some View {
        HaloButtonBody(
            label: configuration.label,
            pressed: configuration.isPressed || forcePressed,
            role: role,
            size: size
        )
    }
}

private struct HaloButtonBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let role: HaloButtonStyle.Role
    let size: HaloButtonStyle.Size

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        label
            .haloTextStyle(HaloTokens.Typography.label)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(foreground.color)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
            .background(background.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.clear), in: shape)
            .overlay {
                if isEnabled, role == .secondary || role == .destructive {
                    shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }

    private var height: CGFloat {
        switch size {
        case .small: 22
        case .regular: 28
        case .large: 36
        }
    }

    private var horizontalPadding: CGFloat {
        switch size {
        case .small: HaloTokens.Spacing.sm
        case .regular: HaloTokens.Spacing.md
        case .large: HaloTokens.Spacing.lg
        }
    }

    private var minWidth: CGFloat? { size == .large && role == .primary ? 120 : nil }

    private var foreground: ColorToken {
        guard isEnabled else { return HaloTokens.Color.ink3 }
        switch role {
        case .primary: return HaloTokens.Color.onGraphite
        case .destructive: return HaloTokens.Color.error
        case .secondary, .plain: return HaloTokens.Color.ink
        }
    }

    private var background: ColorToken? {
        guard isEnabled else { return role == .plain ? nil : HaloTokens.Color.sunken }
        switch role {
        case .primary:
            return pressed
                ? HaloTokens.Color.graphitePressed
                : hovering ? HaloTokens.Color.graphiteHover : HaloTokens.Color.graphite
        case .secondary, .destructive:
            return pressed
                ? HaloTokens.Color.controlPressed : hovering ? HaloTokens.Color.sunken : HaloTokens.Color.surface
        case .plain:
            return pressed ? HaloTokens.Color.controlPressed : hovering ? HaloTokens.Color.sunken : nil
        }
    }
}
