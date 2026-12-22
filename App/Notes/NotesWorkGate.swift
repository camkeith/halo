import Foundation
import HaloCore
import HaloPlatform

/// Background notes work never slows dictation (add-notes-editor D22): the gate is `add-llm-service`'s
/// `DictationGuard` (task 17.1), held from each dictation's `keyDown` until 1 s after the last open session's
/// `settled`, overlapping sessions included. P4 work (the backfill, index passes) and scheduled saves wait while it is
/// held; blur, close and terminate saves do not consult it. The hold-over is timed on the injected clock, so tests
/// move it with a test clock.
@MainActor final class NotesWorkGate {
    static let releaseDelay = DictationGuard.holdOver

    private let clock: any Clock<Duration>
    private var guardState = DictationGuard()
    nonisolated let workAdmission: DictationWorkAdmission

    /// Synchronous admission point for a Vault write that already holds the store's publication lease.
    nonisolated var canPublishVaultWrite: Bool { workAdmission.allowsWork }
    /// The hold-over after the last open session settled; nil when none is running.
    private var holdOver: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var vaultWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    init(clock: any Clock<Duration> = ContinuousClock(), workAdmission: DictationWorkAdmission = .init()) {
        self.clock = clock
        self.workAdmission = workAdmission
    }

    /// A possible press is in transit, a session is open, or the hold-over is running.
    var isHeld: Bool { !workAdmission.allowsWork }

    /// At its own release time the guard is held only by an open session.
    private var hasOpenSession: Bool {
        guardState.isHeld(at: guardState.releaseTime ?? ContinuousClock.now)
    }

    /// The controller calls this on the session transition before handing off journal work.
    func receive(_ signal: DictationSignal) {
        switch signal {
        case .keyDown(let id, _): keyDown(id)
        case .settled(let id, .command, _, _, _): settled(id, holdOver: .zero)
        case .settled(let id, _, _, _, _): settled(id)
        }
    }

    func keyDown(_ session: UUID) {
        workAdmission.setSessionHeld(true)
        guardState.keyDown(session: session)
        holdOver?.cancel()
        holdOver = nil
    }

    /// When the last open session settles, the gate opens 1 s later; a settled event without a keyDown changes
    /// nothing. A voice command has no hold-over of its own (add-voice-commands D3).
    func settled(_ session: UUID, holdOver own: Duration = NotesWorkGate.releaseDelay) {
        let before = guardState.releaseTime
        let now = ContinuousClock.now
        guardState.settled(session: session, at: now, holdOver: own)
        guard let after = guardState.releaseTime, after != before else { return }
        holdOver?.cancel()
        let delay = after - now
        guard delay > .zero else { return endHoldOver() }
        let clock = self.clock
        holdOver = Task { [weak self] in
            do {
                try await clock.sleep(for: delay)
            } catch {
                return
            }
            self?.endHoldOver()
        }
    }

    /// Returns at once when the gate is open, otherwise when it opens.
    func waitUntilOpen() async {
        guard isHeld else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Vault work may be cancelled while the capture gate is still held.
    func waitForVaultWork() async throws {
        try Task.checkCancellation()
        guard isHeld else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    waiter.resume(throwing: CancellationError())
                } else if isHeld {
                    vaultWaiters[id] = waiter
                } else {
                    waiter.resume()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.vaultWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
    }

    #if DEBUG
        var onFixtureWorkReleased: (() -> Void)?

        func endFixture() {
            holdOver?.cancel()
            guardState = DictationGuard()
            endHoldOver()
        }
    #endif

    private func endHoldOver() {
        holdOver = nil
        guard !hasOpenSession else { return }
        workAdmission.setSessionHeld(false)
        #if DEBUG
            if !isHeld { onFixtureWorkReleased?() }
        #endif
        inputDrained()
    }

    /// A modifier was processed without starting a session, or an existing hold just ended.
    func inputDrained() {
        guard !isHeld else { return }
        let ready = waiters
        waiters = []
        for waiter in ready { waiter.resume() }
        let vaultReady = vaultWaiters.values
        vaultWaiters.removeAll()
        for waiter in vaultReady { waiter.resume() }
    }
}
