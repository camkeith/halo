import AppKit

nonisolated protocol AskQuitWork: Sendable {
    /// Answered without awaiting, because `applicationShouldTerminate` must reply at once when Ask is idle.
    func hasWorkBeforeQuit() -> Bool
    func isWriting() async -> Bool
    func drainForQuit() async -> Bool
}

/// Quit while Ask has work (add-ask D57): `.terminateLater` only then, "A reply is still writing." with Wait and Quit
/// while a reply streams, and Cancel or Quit Anyway when a reply still cannot be saved. A logout, restart or shut down
/// never waits on an alert: Halo stops and saves what it can, then quits.
@MainActor final class AskQuit {
    private let runner: any AskQuitWork
    private let present: (NSAlert) -> NSApplication.ModalResponse
    private let systemIsQuitting: @MainActor () -> Bool
    private var pending = false

    init(
        runner: any AskQuitWork, present: @escaping (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
        systemIsQuitting: @escaping @MainActor () -> Bool = { AskQuit.systemIsQuitting() }
    ) {
        self.runner = runner
        self.present = present
        self.systemIsQuitting = systemIsQuitting
    }

    func request(reply: @escaping @MainActor @Sendable (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !pending else { return .terminateLater }
        guard runner.hasWorkBeforeQuit() else { return .terminateNow }
        pending = true
        let unattended = systemIsQuitting()
        Task.detached { [runner] in
            let writing = await runner.isWriting()
            Self.onTerminationRunLoop {
                if writing, !unattended, self.present(Self.makeAlert()) != .alertSecondButtonReturn {
                    self.pending = false
                    reply(false)
                    return
                }
                Task.detached {
                    let saved = await runner.drainForQuit()
                    Self.onTerminationRunLoop {
                        let quit =
                            saved || unattended
                            || self.present(Self.makeSaveFailedAlert()) == .alertSecondButtonReturn
                        if !quit { self.pending = false }
                        reply(quit)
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

    /// The library refused the reply again at Quit. Cancel keeps Halo open for Save Reply; Quit Anyway loses only that
    /// reply's unsaved text, so a library that cannot be written never keeps Halo from quitting.
    static func makeSaveFailedAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Halo couldn’t save an Ask reply."
        alert.informativeText =
            "If you quit now, the reply’s unsaved text is lost. To try again, choose Cancel, open the chat and choose "
            + "Save Reply."
        alert.addButton(withTitle: "Cancel")
        // Not `hasDestructiveAction`: the system draws it red on red, 2.43:1 in light (#119).
        alert.addButton(withTitle: "Quit Anyway").keyEquivalent = ""
        return alert
    }

    /// The quit comes from a logout, restart or shut down, which an alert would stall.
    static func systemIsQuitting() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication),
            let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        else { return false }
        let reasons = [
            kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown,
        ]
        return reasons.contains { OSType($0) == reason }
    }

    /// After .terminateLater, AppKit pumps the modal run loop, not the main dispatch queue.
    nonisolated static func onTerminationRunLoop(_ action: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.default, .modalPanel]) {
            MainActor.assumeIsolated { action() }
        }
    }
}
