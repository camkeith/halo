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
    /// The hold-over after the last open session settled; nil when none is running.
    private var holdOver: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// A session is open, or the hold-over after the last one is still running.
    var isHeld: Bool { hasOpenSession || holdOver != nil }

    /// At its own release time the guard is held only by an open session.
    private var hasOpenSession: Bool {
        guardState.isHeld(at: guardState.releaseTime ?? ContinuousClock.now)
    }

    /// Follows the controller's published signals until the stream ends.
    func follow(_ signals: AsyncStream<DictationSignal>) async {
        for await signal in signals {
            switch signal {
            case .keyDown(let id, _): keyDown(id)
            case .settled(let id, _, _, _, _): settled(id)
            }
        }
    }

    func keyDown(_ session: UUID) {
        guardState.keyDown(session: session)
        holdOver?.cancel()
        holdOver = nil
    }

    /// When the last open session settles, the gate opens 1 s later; a settled event without a keyDown changes
    /// nothing.
    func settled(_ session: UUID) {
        let before = guardState.releaseTime
        guardState.settled(session: session, at: ContinuousClock.now)
        guard let after = guardState.releaseTime, after != before else { return }
        holdOver?.cancel()
        let clock = self.clock
        holdOver = Task { [weak self] in
            do {
                try await clock.sleep(for: Self.releaseDelay)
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

    private func endHoldOver() {
        holdOver = nil
        guard !isHeld else { return }
        let ready = waiters
        waiters = []
        for waiter in ready { waiter.resume() }
    }
}
