import CoreGraphics
import Foundation

/// Kind of body content hanging below the neck (add-notch-island design.md 4.3).
public enum IslandBodyKind: Sendable, Equatable {
    case dial
    case notice
    case drop
}

/// Body width B and the dial / notice / drop size table (design.md 4.3, R25).
public enum BodyWidth {
    /// Content width for the dial and the drop (275 pt content + 12 pt insets).
    public static let dialNeed: CGFloat = 299
    public static let dropNeed: CGFloat = 299
    /// Notice floor when the neck cannot hold `need` centred.
    public static let noticeFloor: CGFloat = 320
    /// Dial / drop floor (same as `dialNeed`).
    public static let dialFloor: CGFloat = 299

    /// Dial body height with a last-dictation row.
    public static let dialHeightWithLast: CGFloat = 152
    /// Dial body height without a last-dictation row (and while capturing).
    public static let dialHeightPlain: CGFloat = 124
    /// Notice body height.
    public static let noticeHeight: CGFloat = 56
    /// Drop body height.
    public static let dropHeight: CGFloat = 76
    /// Minimum non-zero shoulder (design.md 4.3: never a ledge between 0 and 12).
    public static let minimumShoulder: CGFloat = 12
    /// Extra width added when the body must flare past the neck (`W + 24`).
    public static let flarePadding: CGFloat = 24

    /// The live notice body: the floor, or the notice's need when it is wider (fix-secure-field-history D5). Used for
    /// both the panel frame and the hull, so a long notice is never clipped.
    public static func noticeBody(kind: NoticeKind) -> CGFloat {
        max(noticeFloor, kind.need)
    }

    /// Neck width W = N + 2×overdraw + wL + wR.
    public static func neckWidth(n: CGFloat, wL: CGFloat, wR: CGFloat) -> CGFloat {
        n + 2 * HaloTokens.Island.overdraw + max(0, wL) + max(0, wR)
    }

    /// Half-neck extents from the notch centre: N/2 + overdraw + wing.
    public static func leftExtent(n: CGFloat, wL: CGFloat) -> CGFloat {
        n / 2 + HaloTokens.Island.overdraw + max(0, wL)
    }

    public static func rightExtent(n: CGFloat, wR: CGFloat) -> CGFloat {
        n / 2 + HaloTokens.Island.overdraw + max(0, wR)
    }

    /// Body width B for the given content need and current neck (design.md 4.3).
    public static func width(
        need: CGFloat, kind: IslandBodyKind, wL: CGFloat, wR: CGFloat, n: CGFloat
    ) -> CGFloat {
        let overdraw = HaloTokens.Island.overdraw
        let left = n / 2 + overdraw + max(0, wL)
        let right = n / 2 + overdraw + max(0, wR)
        let w = left + right
        let capacity = 2 * min(left, right)
        let floor: CGFloat =
            switch kind {
            case .notice: noticeFloor
            case .dial, .drop: dialFloor
            }

        var b: CGFloat
        if need <= capacity {
            b = w  // straight drop
        } else {
            b = max(need, floor, w + flarePadding)
        }

        // Grow until neither shoulder sits in (0, 12).
        while true {
            let shoulderL = b / 2 - left
            let shoulderR = b / 2 - right
            let leftBad = shoulderL > 0 && shoulderL < minimumShoulder
            let rightBad = shoulderR > 0 && shoulderR < minimumShoulder
            if !leftBad && !rightBad { break }
            if leftBad {
                b = 2 * (left + minimumShoulder)
            }
            if rightBad {
                b = max(b, 2 * (right + minimumShoulder))
            }
        }
        return b
    }

    /// Left and right shoulder widths for a centred body of width `b` (0 when straight drop).
    public static func shoulders(b: CGFloat, wL: CGFloat, wR: CGFloat, n: CGFloat) -> (
        left: CGFloat, right: CGFloat
    ) {
        let left = leftExtent(n: n, wL: wL)
        let right = rightExtent(n: n, wR: wR)
        return (b / 2 - left, b / 2 - right)
    }
}
