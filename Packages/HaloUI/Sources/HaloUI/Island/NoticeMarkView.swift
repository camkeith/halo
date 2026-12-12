import SwiftUI

/// A notice's mark (improve-notch-island D16, report 17 §5.1): the ink-3 still hourglass, never gold, with the
/// role as a filled badge inside a 1.5 pt knockout ring, so the role reads by shape without colour. Without a
/// role it is the idle mark of an open dial. The notch and the floating bar's card draw the same view; `ring`
/// is the ground behind it (`island-hull` in the notch, `bar-tint` on the bar).
public struct NoticeMarkView: View {
    private let role: HaloNotice.Role?
    private let ring: ColorToken
    private let ribbonHeight: CGFloat
    private let badgeSide: CGFloat

    /// `badgeSide` is the badge glyph's size: 11 pt (`island.badge`, chosen over 9 pt from the snapshots in task
    /// 15.2; report 17 §5.1); the 9 pt fixture passes 9.
    public init(
        role: HaloNotice.Role?, ring: ColorToken = HaloTokens.Color.islandHull, ribbonHeight: CGFloat = 18,
        badgeSide: CGFloat = HaloTokens.Island.badge
    ) {
        self.role = role
        self.ring = ring
        self.ribbonHeight = ribbonHeight
        self.badgeSide = badgeSide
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
        MarkBadge(symbol: role.badgeSymbol, tint: Self.tint(role), ring: ring, side: badgeSide)
    }

    static func tint(_ role: HaloNotice.Role) -> ColorToken {
        switch role {
        case .info: HaloTokens.Color.info
        case .warning: HaloTokens.Color.warning
        case .error: HaloTokens.Color.error
        }
    }
}

/// A filled symbol inside a 1.5 pt knockout ring on the mark's corner: a notice's role, or Paused on the notch's
/// live wing (report 17 S5), so the state reads by shape as well as by the dimmed fill.
struct MarkBadge: View {
    let symbol: String
    let tint: ColorToken
    var ring: ColorToken = HaloTokens.Color.islandHull
    var side: CGFloat = HaloTokens.Island.badge

    var body: some View {
        ZStack {
            Circle().fill(ring.color).frame(width: side + 3, height: side + 3)
            Image(systemName: symbol)
                .font(.system(size: side, weight: .semibold))
                .foregroundStyle(tint.color)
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
