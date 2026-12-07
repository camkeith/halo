import Foundation
import HaloPlatform

/// Background notes work never slows dictation (add-notes-editor D22): the gate is held from each dictation's
/// `keyDown` until 1 s after its `settled`, overlapping sessions included. P4 work (the backfill, index passes) and
/// idle saves wait while it is held; blur, close and terminate saves do not consult it. When `add-llm-service`'s
/// `DictationGuard` is on develop, it replaces this (task 17.1).
@MainActor final class NotesWorkGate {
    static let releaseDelay = Duration.seconds(1)

    private let clock: any Clock<Duration>
    /// Sessions between `keyDown` and their release.
    private var open: Set<UUID> = []
    private var releases: [UUID: Task<Void, Never>] = [:]
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    var isHeld: Bool { !open.isEmpty }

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
        releases.removeValue(forKey: session)?.cancel()
        open.insert(session)
    }

    /// Releases the session 1 s after it settled.
    func settled(_ session: UUID) {
        guard open.contains(session) else { return }
        releases[session]?.cancel()
        let clock = self.clock
        releases[session] = Task { [weak self] in
            do {
                try await clock.sleep(for: Self.releaseDelay)
            } catch {
                return
            }
            self?.release(session)
        }
    }

    /// Returns at once when the gate is open, otherwise when it opens.
    func waitUntilOpen() async {
        guard isHeld else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release(_ session: UUID) {
        releases[session] = nil
        open.remove(session)
        guard open.isEmpty else { return }
        let ready = waiters
        waiters = []
        for waiter in ready { waiter.resume() }
    }
}
