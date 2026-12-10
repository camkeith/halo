import AppKit

nonisolated protocol AskQuitWork: Sendable {
    func isWriting() async -> Bool
    func drainForQuit() async -> Bool
}

@MainActor final class AskQuit {
    private let runner: any AskQuitWork
    private let present: (NSAlert) -> NSApplication.ModalResponse
    private var pending = false

    init(runner: any AskQuitWork, present: @escaping (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        self.runner = runner
        self.present = present
    }

    func request(reply: @escaping @MainActor @Sendable (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !pending else { return .terminateLater }
        pending = true
        Task.detached { [runner] in
            let writing = await runner.isWriting()
            Self.onTerminationRunLoop {
                if writing, self.present(Self.makeAlert()) != .alertSecondButtonReturn {
                    self.pending = false
                    reply(false)
                    return
                }
                Task.detached {
                    let saved = await runner.drainForQuit()
                    Self.onTerminationRunLoop {
                        if !saved {
                            let alert = NSAlert()
                            alert.messageText = "Halo couldn’t save an Ask reply."
                            alert.informativeText =
                                "Halo stayed open. Open the chat and choose Save Reply to try again."
                            alert.addButton(withTitle: "OK")
                            _ = self.present(alert)
                            self.pending = false
                        }
                        reply(saved)
                    }
                }
            }
        }
        return .terminateLater
    }

    static func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "A reply is still writing."
        alert.addButton(withTitle: "Wait")
        alert.addButton(withTitle: "Quit").keyEquivalent = ""
        return alert
    }

    /// After .terminateLater, AppKit pumps the modal run loop, not the main dispatch queue.
    nonisolated static func onTerminationRunLoop(_ action: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.default, .modalPanel]) {
            MainActor.assumeIsolated { action() }
        }
    }
}
