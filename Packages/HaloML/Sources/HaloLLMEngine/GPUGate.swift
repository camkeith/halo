import Foundation
import HaloCore

/// The service side of the dictation guard (add-llm-service D9). While held, no new GPU work starts: generation
/// waits at its next step boundary, loader threads park between chunks and verification pauses between reads.
///
/// Messages are ordered by sequence number and an older sequence is ignored. A repeated `held` with the same
/// sequence is the app's heartbeat (every 20 s). The gate releases only on a `released` message, on the
/// connection's invalidation, or after two missed heartbeats (45 s with no guard message), each with a notice;
/// there is no elapsed-time release while heartbeats arrive, so a long hands-free dictation stays protected.
public actor GPUGate {
    /// Two missed 20 s heartbeats (D9).
    public static let silenceRelease: Duration = .seconds(45)

    /// The held state for threads that cannot await: loader threads and verification.
    public nonisolated let flag = HeldFlag()

    private let now: @Sendable () -> ContinuousClock.Instant
    private let watchdogInterval: Duration?
    private var held = false
    private var sequence: UInt64 = 0
    private var lastMessage: ContinuousClock.Instant
    private var heldSince: ContinuousClock.Instant?
    private var heldTotal: Duration = .zero
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var watchdog: Task<Void, Never>?

    /// `watchdogInterval` is how often a held gate checks for silence; nil leaves it to `checkSilence()` (tests).
    public init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, watchdogInterval: Duration? = .seconds(5)
    ) {
        self.now = now
        self.watchdogInterval = watchdogInterval
        lastMessage = now()
    }

    public var isHeld: Bool { held }

    /// Total time the gate has been held so far, including a hold in progress. Timers subtract it to exclude
    /// paused time.
    public var heldDuration: Duration {
        heldTotal + (heldSince.map { now() - $0 } ?? .zero)
    }

    /// A guard message from the app. A message older than the last one accepted is ignored.
    public func setGuard(held newHeld: Bool, sequence newSequence: UInt64) {
        guard newSequence >= sequence else { return }
        sequence = newSequence
        lastMessage = now()
        update(held: newHeld)
    }

    /// The app's connection ended: release, and accept the next client's sequence from zero.
    public func connectionInvalidated() {
        sequence = 0
        if held { HaloLog.llm.notice("llm guard released reason=invalidated") }
        update(held: false)
    }

    /// Releases a held gate that has heard nothing for 45 s.
    public func checkSilence() {
        guard held, now() - lastMessage >= Self.silenceRelease else { return }
        HaloLog.llm.notice("llm guard released reason=missedHeartbeats")
        update(held: false)
    }

    /// Returns at once when open; otherwise when the gate opens or the task is cancelled. True when it waited.
    @discardableResult
    public func waitUntilOpen() async -> Bool {
        guard held else { return false }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || !held {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.resumeWaiter(id) }
        }
        return true
    }

    private func resumeWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }

    private func update(held newHeld: Bool) {
        guard newHeld != held else { return }
        held = newHeld
        flag.set(newHeld)
        if newHeld {
            heldSince = now()
            startWatchdog()
        } else {
            if let heldSince { heldTotal += now() - heldSince }
            heldSince = nil
            watchdog?.cancel()
            watchdog = nil
            let resumed = waiters.values
            waiters = [:]
            for waiter in resumed { waiter.resume() }
        }
    }

    private func startWatchdog() {
        guard let watchdogInterval else { return }
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: watchdogInterval) } catch { return }
                await self?.checkSilence()
            }
        }
    }
}

/// A held flag that blocking threads can wait on (D7: a held guard parks each loader thread between chunks).
public final class HeldFlag: ChunkGate, @unchecked Sendable {
    // NSCondition guards `held`.
    private let condition = NSCondition()
    private var held = false

    public init() {}

    public var isHeld: Bool {
        condition.lock()
        defer { condition.unlock() }
        return held
    }

    public func set(_ newValue: Bool) {
        condition.lock()
        held = newValue
        condition.broadcast()
        condition.unlock()
    }

    public func waitWhileHeld() {
        condition.lock()
        while held { condition.wait() }
        condition.unlock()
    }
}
