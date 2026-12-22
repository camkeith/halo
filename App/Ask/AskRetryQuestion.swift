import AppKit

/// The question before Retry on an answer whose changes stand (add-agent-tools D14), as a sheet on the chat's window:
/// Undo and Retry, Keep and Retry, Cancel. Return answers Undo and Retry, Escape Cancel.
enum AskRetryQuestion {
    static func makeAlert(changes count: Int) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = AskSession.retryQuestion(count)
        alert.addButton(withTitle: "Undo and Retry")
        alert.addButton(withTitle: "Keep and Retry")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }

    static func choice(_ response: NSApplication.ModalResponse) -> AskSession.RetryChoice {
        switch response {
        case .alertFirstButtonReturn: .undoAndRetry
        case .alertSecondButtonReturn: .keepAndRetry
        default: .cancel
        }
    }

    /// Asks on `window`; without one, it keeps the changes, as Retry did before.
    @MainActor static func ask(changes count: Int, in window: NSWindow?) async -> AskSession.RetryChoice {
        guard let window else { return .keepAndRetry }
        return choice(await makeAlert(changes: count).beginSheetModal(for: window))
    }
}
