import SwiftUI

/// The "leaves this Mac" cartouche (DESIGN.md "hallmark-leaves-mac", "Ask"): solid and un-debossed, unlike the
/// provenance hallmark, with the warning color's triangle glyph, text and 1 pt border on `surface`, and the
/// chamfered corners. It names the hosts a download reaches. Never gold.
public struct LeavesMacCartouche: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .haloTextStyle(HaloTokens.Typography.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(HaloTokens.Color.warning.color)
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .padding(.vertical, HaloTokens.Spacing.xs)
        .background {
            ChamferedRectangle(cut: HaloTokens.Radius.xs)
                .fill(HaloTokens.Color.surface.color)
        }
        .overlay {
            ChamferedRectangle(cut: HaloTokens.Radius.xs)
                .stroke(HaloTokens.Color.warning.color, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}
