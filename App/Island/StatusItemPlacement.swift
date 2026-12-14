import AppKit
import HaloUI
import Observation

/// Whether Halo's status item is parked behind the camera housing (improve-notch-island D7, report 17 §2.7, O16).
/// The live link checks the item's window frame on screen changes and on that window's move and resize; the item
/// counts as hidden when its frame (global) intersects the housing grown by 1 pt or lies outside the menu bar strip.
/// Window occlusion is never consulted: it is unreliable for status items.
@MainActor @Observable final class StatusItemPlacement {
    /// The App's one answer, read by Settings › General and Diagnostics for their line.
    static let current = StatusItemPlacement()

    var hidden = false

    /// The line Settings › General and Diagnostics show while the item is hidden.
    static let hiddenLine = "Halo's menu bar icon is hidden behind the camera"
    /// The link beside it opens System Settings › Menu Bar.
    static let linkTitle = "Menu Bar Settings"
    static let linkSymbol = "arrow.up.forward.app"
    static let menuBarSettingsURL = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")

    /// True when the frame meets the housing grown by 1 pt or leaves the menu bar strip. No frame (no window yet)
    /// or no notch: not hidden.
    nonisolated static func isHidden(itemFrame: CGRect?, metrics: NotchMetrics?) -> Bool {
        guard let frame = itemFrame, let metrics, !frame.isEmpty else { return false }
        let housing = metrics.housing.insetBy(dx: -1, dy: -1)
        if frame.intersects(housing) { return true }
        let strip = CGRect(
            x: metrics.frame.minX, y: metrics.top - metrics.m, width: metrics.frame.width, height: metrics.m)
        return !strip.insetBy(dx: -0.5, dy: -0.5).contains(frame)
    }

    /// Where a notice whose home is the menu line or Halo Needs Attention goes while the item is hidden (D7 (4)).
    enum Fallback: Equatable {
        case dictations, mainWindow
    }

    /// Dictation outcomes (the D rows) go to Dictations; everything else to the main window. Nil when the home
    /// stays as it is (the item is visible, or the home is not the menu line or the attention state).
    nonisolated static func fallback(for notice: HaloNotice, statusItemHidden: Bool) -> Fallback? {
        guard statusItemHidden else { return nil }
        switch notice.home {
        case .menuLine, .attention:
            return notice.row.rawValue.hasPrefix("d") ? .dictations : .mainWindow
        case .dictations, .models, .diagnostics, .statusMenu, .none:
            return nil
        }
    }
}
