import AppKit

/// Keeps one AppKit termination request outstanding through the flush, retries and any failure alert.
@MainActor final class NoteTermination {
    enum Choice { case retry, cancel, discard }

    private let coordinator: NotesCoordinator
    private let progressDelay: Duration
    private let showProgress: (Bool) -> Void
    private let chooseAfterFailure: () -> Choice
    private var waiting = false

    init(
        coordinator: NotesCoordinator, progressDelay: Duration = .seconds(2),
        showProgress: @escaping (Bool) -> Void, chooseAfterFailure: @escaping () -> Choice
    ) {
        self.coordinator = coordinator
        self.progressDelay = progressDelay
        self.showProgress = showProgress
        self.chooseAfterFailure = chooseAfterFailure
    }

    convenience init(coordinator: NotesCoordinator) {
        var progress: NSPanel?
        self.init(coordinator: coordinator) { visible in
            if visible {
                let panel = Self.progressPanel()
                progress = panel
                panel.center()
                panel.orderFrontRegardless()
            } else {
                progress?.orderOut(nil)
                progress = nil
            }
        } chooseAfterFailure: {
            switch Self.failureAlert().runModal() {
            case .alertFirstButtonReturn: .retry
            case .alertThirdButtonReturn: .discard
            default: .cancel
            }
        }
    }

    static func progressPanel() -> NSPanel {
        let label = NSTextField(labelWithString: "Still saving your notes…")
        label.alignment = .center
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 64),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Quit Halo"
        panel.level = .floating
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: (300 - label.frame.width) / 2, y: (64 - label.frame.height) / 2))
        panel.contentView?.addSubview(label)
        panel.setAccessibilityLabel(label.stringValue)
        return panel
    }

    static func failureAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Halo couldn't save your notes."
        alert.informativeText = "If you quit without saving, your unsaved edits will be lost."
        alert.addButton(withTitle: "Try Again").keyEquivalent = "\r"
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        // Not `hasDestructiveAction`: the system draws it red on red, 2.43:1 in light (#119).
        alert.addButton(withTitle: "Quit Without Saving").keyEquivalent = ""
        return alert
    }

    func request(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !waiting else { return .terminateLater }
        waiting = true
        Task {
            let shouldQuit = await saveBeforeQuit()
            waiting = false
            reply(shouldQuit)
        }
        return .terminateLater
    }

    private func saveBeforeQuit() async -> Bool {
        while true {
            var showingProgress = false
            let notice = Task {
                do {
                    try await Task.sleep(for: progressDelay)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                showingProgress = true
                showProgress(true)
            }
            let saved = await coordinator.flushForQuit()
            notice.cancel()
            if showingProgress { showProgress(false) }
            if saved { return true }

            switch chooseAfterFailure() {
            case .retry: continue
            case .cancel: return false
            case .discard: return true
            }
        }
    }
}
