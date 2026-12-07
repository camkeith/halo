import SwiftUI

/// A notice's mark (improve-notch-island D16, report 17 §5.1): the ink-3 still hourglass, never gold, with the
/// role as a filled badge inside a 1.5 pt knockout ring, so the role reads by shape without colour. Without a
/// role it is the idle mark of an open dial. The notch and the floating bar's card draw the same view; `ring`
/// is the ground behind it (`island-hull` in the notch, `bar-tint` on the bar).
public struct NoticeMarkView: View {
    private let role: HaloNotice.Role?
    private let ring: ColorToken
    private let ribbonHeight: CGFloat

    public init(role: HaloNotice.Role?, ring: ColorToken = HaloTokens.Color.islandHull, ribbonHeight: CGFloat = 18) {
        self.role = role
        self.ring = ring
        self.ribbonHeight = ribbonHeight
    }

    public var body: some View {
        StillHourglass()
            .fill(HaloTokens.Color.ink3.color)
            .frame(width: ribbonHeight, height: ribbonHeight)
            .overlay(alignment: .bottomTrailing) {
                if let role {
                    badge(role).offset(x: 4, y: 4)
                }
            }
            .accessibilityHidden(true)
    }

    private func badge(_ role: HaloNotice.Role) -> some View {
        let side = HaloTokens.Island.badge
        return ZStack {
            Circle().fill(ring.color).frame(width: side + 3, height: side + 3)
            Image(systemName: role.badgeSymbol)
                .font(.system(size: side, weight: .semibold))
                .foregroundStyle(Self.tint(role).color)
        }
    }

    static func tint(_ role: HaloNotice.Role) -> ColorToken {
        switch role {
        case .info: HaloTokens.Color.info
        case .warning: HaloTokens.Color.warning
        case .error: HaloTokens.Color.error
        }
    }
}

/// The thick ribbon outline as a SwiftUI shape, flipped from the samples' y-up box.
struct StillHourglass: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / HourglassPath.canvas
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: rect.minX, ty: rect.maxY)
        guard let path = HourglassPath.ribbon().copy(using: &transform) else { return Path() }
        return Path(path)
    }
}
