#if DEBUG
    import AppKit

    /// The `make g0` insertion target (add-dictation-cleanup design.md D13): a Debug-only window in Halo with a native
    /// `NSTextView`. The runner hands the controller this window as the frontmost app and its text view as the field,
    /// so the real inserter writes into it on the main actor (`OwnWindowText`) and never types into another app.
    final class G0TargetWindow {
        let window: NSWindow
        let textView: NSTextView

        init() {
            let scroll = NSTextView.scrollableTextView()
            // scrollableTextView() always makes an NSTextView document view.
            textView = scroll.documentView as? NSTextView ?? NSTextView()
            textView.isRichText = false
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.title = "G0 Target"
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            window.center()
        }

        /// Shows the window, makes it key with the text view focused, and activates Halo.
        func show() {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(textView)
            NSApp.activate()
        }

        /// Present the test window while the owner can still select it, before warmup or trial timing.
        func waitForVaultStart() async throws {
            window.subtitle = "Click the text area to start the Vault test"
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.orderFrontRegardless()
            show()
            try await waitForInitialFocus(timeout: .seconds(90))
            window.subtitle = "Keep this window in front during the test"
        }

        /// Give macOS time to activate a newly shown test window before the measured trials start.
        func waitForInitialFocus(timeout: Duration = .seconds(15)) async throws {
            let deadline = ContinuousClock.now + timeout
            while let refusal = refusal(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier) {
                guard ContinuousClock.now < deadline else { throw refusal }
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        /// Empties the text view and puts focus back on it, so every trial inserts into the same state.
        func reset() {
            textView.string = ""
            if !window.isKeyWindow || !NSApp.isActive { show() }
            window.makeFirstResponder(textView)
        }

        func trialRefusal() -> G0TargetRefusal? {
            let result = refusal(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
            if result != nil {
                let keyWindow = NSApp.keyWindow
                let key = keyWindow.map { $0 === window ? "target" : "other" } ?? "none"
                print("g0 target focus key=\(key) visible=\(window.isVisible) miniaturized=\(window.isMiniaturized)")
            }
            return result
        }

        /// Why this window cannot take a dictation now, or nil when Halo is the frontmost app, this window is its key
        /// window and the text view has focus (#174). `frontmostPID` is the frontmost app's process id.
        func refusal(frontmostPID: pid_t?) -> G0TargetRefusal? {
            G0TargetRefusal.check(
                frontmostPID: frontmostPID, ownPID: ProcessInfo.processInfo.processIdentifier,
                isKeyWindow: window.isKeyWindow, textViewHasFocus: window.firstResponder === textView)
        }
    }

    /// Why `make g0` stops instead of dictating (#174): macOS can refuse Halo's activation, and a run that went on
    /// would measure a window the owner is not looking at, with another app taking the keyboard.
    nonisolated enum G0TargetRefusal: Error, Equatable, CustomStringConvertible {
        case notFrontmost
        case notKeyWindow
        case notFocused

        /// The first check that fails, in this order: Halo frontmost, the G0 Target window key, its text view focused.
        static func check(
            frontmostPID: pid_t?, ownPID: pid_t, isKeyWindow: Bool, textViewHasFocus: Bool
        ) -> G0TargetRefusal? {
            guard frontmostPID == ownPID else { return .notFrontmost }
            guard isKeyWindow else { return .notKeyWindow }
            guard textViewHasFocus else { return .notFocused }
            return nil
        }

        var description: String {
            switch self {
            case .notFrontmost: "target not frontmost: another app is frontmost, so no trial runs"
            case .notKeyWindow: "target not frontmost: the G0 Target window is not Halo's key window"
            case .notFocused: "target not frontmost: the G0 Target text view does not have focus"
            }
        }
    }
#endif
