#if DEBUG
    import AppKit

    /// The `make g0` insertion target (add-dictation-cleanup design.md D13): a Debug-only window in Halo with a native
    /// `NSTextView`, key and first responder, so dictation inserts through the real planner and AX write into Halo's
    /// own window and never types into another app.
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

        /// Empties the text view and puts focus back on it, so every trial inserts into the same state.
        func reset() {
            textView.string = ""
            if !window.isKeyWindow || !NSApp.isActive { show() }
            window.makeFirstResponder(textView)
        }
    }
#endif
