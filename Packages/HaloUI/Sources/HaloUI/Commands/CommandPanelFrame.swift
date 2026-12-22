import CoreGraphics

/// Where the voice command panel sits (add-voice-commands D6): 8 pt under the text it reads, above it when there is no
/// room, and always inside the screen. The side depends on the text and the screen only, so a growing result never
/// makes the panel jump. Under the text its top edge stays put; above it, the edge next to the text does.
public enum CommandPanelFrame {
    public static let width: CGFloat = 480
    static let gap: CGFloat = 8
    static let margin: CGFloat = 12
    /// Less room than this on a side counts as none.
    static let wantedHeight: CGFloat = 320

    public static func frame(anchor: CGRect, height: CGFloat, visibleFrame: CGRect) -> CGRect {
        // An anchor with an edge that is not finite (another app's bounds are untrusted) would give a NaN frame, and
        // `NSWindow.setFrame` raises on one: such a panel opens in the middle of the screen instead.
        let edges = [anchor.minX, anchor.minY, anchor.maxX, anchor.maxY]
        let anchor =
            edges.allSatisfy(\.isFinite)
            ? anchor : CGRect(x: visibleFrame.midX - Self.width / 2, y: visibleFrame.midY, width: Self.width, height: 1)
        let screen = visibleFrame.insetBy(
            dx: min(margin, visibleFrame.width / 4), dy: min(margin, visibleFrame.height / 4))
        let cap = min((visibleFrame.height * 0.6).rounded(), screen.height)
        let wanted = min(wantedHeight, cap)
        let width = min(width, screen.width)
        let x = min(max(anchor.minX, screen.minX), screen.maxX - width)
        let under = min(anchor.minY, screen.maxY) - gap - screen.minY
        let over = screen.maxY - max(anchor.maxY, screen.minY) - gap
        if under >= wanted {
            let height = min(height, cap, under)
            let top = min(anchor.minY - gap, screen.maxY)
            return CGRect(x: x, y: top - height, width: width, height: height)
        }
        if over >= wanted {
            return CGRect(
                x: x, y: max(anchor.maxY + gap, screen.minY), width: width, height: min(height, cap, over))
        }
        // The text fills the screen: over its lower end.
        let height = min(height, cap)
        return CGRect(x: x, y: screen.minY + cap - height, width: width, height: height)
    }

    /// The panel after the person moved it: its top left corner stays, as far as the screen allows.
    public static func resized(_ frame: CGRect, height: CGFloat, visibleFrame: CGRect) -> CGRect {
        let height = min(height, (visibleFrame.height * 0.6).rounded())
        let y = max(frame.maxY - height, visibleFrame.minY)
        return CGRect(x: frame.minX, y: y, width: frame.width, height: height)
    }
}
