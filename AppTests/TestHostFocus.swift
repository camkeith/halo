import AppKit

/// Gives the test host the state of the frontmost app without taking the Mac's real focus (fix-key-window-tests, #190).
///
/// Only the frontmost app's windows can become key, and macOS refuses `NSApp.activate()` while a person works in
/// another app or another job holds the desktop, as on the self-hosted runner. So before the first test:
///
/// - the host becomes an accessory app, whose windows open on the active Space even over another app in full screen
///   (a regular app's windows open on a Space nobody sees, and AppKit leaves those out of the AX tree);
/// - AppKit gets the event WindowServer sends on activation, so `NSApp.isActive`, `makeKeyAndOrderFront`, popovers and
///   SwiftUI focus behave as in the frontmost app;
/// - the opposite event is dropped, so another app coming forward never takes the key window from a running test.
/// - when a key nonactivating panel (Quick Ask's, an attachment preview) closes, AppKit clears the active state without
///   an event or a notification, so after any window resigns key or closes the host takes the active state back, and
///   later suites still get key windows.
///
/// `NSWorkspace.frontmostApplication` still names the real frontmost app, so a test must not wait for Halo there.
@objc(HaloTestHostFocus) final class TestHostFocus: NSObject {
    /// XCTest creates the bundle's principal class on the main thread as it loads the bundle.
    override init() {
        super.init()
        MainActor.assumeIsolated { Self.install() }
    }

    @MainActor private static func install() {
        NSApp.setActivationPolicy(.accessory)
        _ = NSEvent.addLocalMonitorForEvents(matching: .appKitDefined) { event in
            event.subtype == .applicationDeactivated ? nil : event
        }
        // Closing a key nonactivating panel clears the active state without an event or a notification.
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { if !NSApp.isActive { activate() } }
                }
            }
        }
        // AppKit clears the active state once, at the app's first event; take that event before activating.
        NSApp.postEvent(event(.applicationDefined), atStart: true)
        _ = NSApp.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
        activate()
    }

    @MainActor private static func activate() {
        NSApp.sendEvent(event(.appKitDefined, subtype: NSEvent.EventSubtype.applicationActivated.rawValue))
    }

    @MainActor static func event(_ type: NSEvent.EventType, subtype: Int16 = 0) -> NSEvent {
        NSEvent.otherEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, subtype: subtype, data1: 0, data2: 0)!
    }
}
