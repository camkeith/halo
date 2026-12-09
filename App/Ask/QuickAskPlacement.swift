import Foundation
import HaloUI

/// The initial position is relative to the screen's visible frame, not the global origin.
struct QuickAskPlacement {
    let visibleFrame: CGRect

    var width: CGFloat { min(HaloTokens.Layout.quickAskWidth, max(1, visibleFrame.width - 48)) }
    var bottom: CGFloat {
        let preferred = visibleFrame.minY + max(160, (0.28 * visibleFrame.height).rounded())
        return min(preferred, visibleFrame.minY + max(0, visibleFrame.height - 212))
    }
    var heightCap: CGFloat { max(1, min(720, visibleFrame.maxY - 12 - bottom)) }

    func frame(height: CGFloat) -> CGRect {
        CGRect(x: visibleFrame.midX - width / 2, y: bottom, width: width, height: min(height, heightCap))
    }
}
