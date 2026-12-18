import AppKit
import ApplicationServices
import CoreGraphics
import HaloPlatform
import HaloUI

/// Full-screen read for hover and notices. Runs on `AXReader`'s serial thread.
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
        #if !HALO_APP_STORE
            let application = AXUIElementCreateApplication(pid)
            AXMessaging.prepare(application)
            var raw: CFTypeRef?
            let copied = AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &raw)
            guard copied == .success, let raw else { return windowListFact(pid: pid, screen: screen) }
            let window = raw as! AXUIElement
            AXMessaging.prepare(window)
            var flag: CFTypeRef?
            let read = AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &flag)
            if read == .success, let flag {
                if let value = flag as? Bool { return value ? .attributeTrue : .normalWindow }
                if let number = flag as? NSNumber { return number.boolValue ? .attributeTrue : .normalWindow }
                return .normalWindow
            }
        #endif
        return windowListFact(pid: pid, screen: screen)
    }

    /// With no AX answer (including without a typing grant), use only on-screen window bounds.
    nonisolated private static func windowListFact(pid: pid_t, screen: CGRect) -> IslandFullScreenFact {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return .timeout
        }
        let covered = info.contains { row in
            guard row[kCGWindowOwnerPID as String] as? Int == Int(pid),
                row[kCGWindowLayer as String] as? Int == 0,
                let box = row[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: box as CFDictionary)
            else { return false }
            return bounds.contains(screen.insetBy(dx: 2, dy: 2))
        }
        return .attributeMissing(fullWidth: covered)
    }
}
