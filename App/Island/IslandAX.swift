import AppKit
import ApplicationServices
import CoreGraphics
import HaloPlatform
import HaloUI

/// Full-screen read for the hover gate (design.md R10). Runs on `AXReader`'s serial thread.
/// Sets a 0.1 s messaging timeout on the application element and on the focused window it returns.
/// Never calls `AXUIElementSetMessagingTimeout` on the system-wide element. Never used for Halo's own pid, whose key
/// window is read from AppKit on the main actor (`ownFact`, add-dictation D20).
enum IslandFullScreenProbe: Sendable {
    /// Halo's own frontmost window: full screen, a normal window, or no key window (unknown, so click-only like a
    /// timed-out read).
    static func ownFact(keyWindowIsFullScreen: Bool?) -> IslandFullScreenFact {
        guard let keyWindowIsFullScreen else { return .timeout }
        return keyWindowIsFullScreen ? .attributeTrue : .normalWindow
    }

    nonisolated static func fact(pid: pid_t, screen: CGRect) -> IslandFullScreenFact {
        guard pid > 0 else { return .timeout }
        let application = AXUIElementCreateApplication(pid)
        AXMessaging.prepare(application)
        var raw: CFTypeRef?
        let copied = AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &raw)
        guard copied == .success, let raw else { return .timeout }
        let window = raw as! AXUIElement
        AXMessaging.prepare(window)
        var flag: CFTypeRef?
        let read = AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &flag)
        if read == .success, let flag {
            if let value = flag as? Bool { return value ? .attributeTrue : .normalWindow }
            if let number = flag as? NSNumber { return number.boolValue ? .attributeTrue : .normalWindow }
            return .normalWindow
        }
        return .attributeMissing(fullWidth: covers(pid: pid, screen: screen))
    }

    /// Width fallback when the full-screen attribute is missing. Bounds only; window names are not read.
    nonisolated private static func covers(pid: pid_t, screen: CGRect) -> Bool {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for row in info {
            guard let owner = row[kCGWindowOwnerPID as String] as? Int, pid_t(owner) == pid else { continue }
            guard let box = row[kCGWindowBounds as String] as? [String: Any] else { continue }
            let width = (box["Width"] as? NSNumber)?.doubleValue ?? 0
            if width >= Double(screen.width) - 2 { return true }
        }
        return false
    }
}
