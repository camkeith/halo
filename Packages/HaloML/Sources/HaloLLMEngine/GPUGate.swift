import Foundation
import HaloCore

/// The service side of the dictation guard (add-llm-service D9). While held, no new GPU work starts: generation
/// waits at its next step boundary, loader threads park between chunks and verification pauses between reads.
///
/// Sequences and heartbeats belong to one connection. The gate remains held while any connection holds it;
/// release, invalidation and missed heartbeats (45 s without an update) affect only that connection.
public actor GPUGate {
    /// Two missed 20 s heartbeats (D9).
    public static let silenceRelease: Duration = .seconds(45)

    /// The held state for threads that cannot await: loader threads and verification.
    public nonisolated let flag = HeldFlag()

    private let now: @Sendable () -> ContinuousClock.Instant
    private let watchdogInterval: Duration?
    private var held = false
    private struct Hold {
        var sequence: UInt64
        var held: Bool
        var lastMessage: ContinuousClock.Instant
    }

    private var holds: [UUID?: Hold] = [:]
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
    }

    public var isHeld: Bool { held }

    /// How many callers wait for the gate to open (tests).
    var waiterCount: Int { waiters.count }

    /// Total time the gate has been held so far, including a hold in progress. Timers subtract it to exclude
    /// paused time.
    public var heldDuration: Duration {
        heldTotal + (heldSince.map { now() - $0 } ?? .zero)
    }

    /// Ignore messages older than the last accepted sequence on this connection.
    func setGuard(
        held: Bool, sequence: UInt64, session: UUID? = nil, isCurrent: @Sendable () -> Bool = { true }
    ) {
        guard sequence >= (holds[session]?.sequence ?? 0) else { return }
        let instant = now()
        guard isCurrent() else { return }
        holds[session] = Hold(sequence: sequence, held: held, lastMessage: instant)
        refreshHeldState()
    }

    /// Forget only the invalidated connection, never a different hold or its sequence.
    func connectionInvalidated(session: UUID? = nil) {
        guard holds.removeValue(forKey: session)?.held == true else { return }
        if refreshHeldState() { HaloLog.llm.notice("llm guard released reason=invalidated") }
    }

    /// Drop silent holds without resetting their sequence or expiring another connection's heartbeat.
    public func checkSilence() {
        guard held else { return }
        let instant = now()
        for (session, hold) in holds where hold.held && instant - hold.lastMessage >= Self.silenceRelease {
            holds[session]?.held = false
        }
        if refreshHeldState() { HaloLog.llm.notice("llm guard released reason=missedHeartbeats") }
    }

    @discardableResult
    private func refreshHeldState() -> Bool {
        let wasHeld = held
        update(held: holds.values.contains { $0.held })
        return wasHeld && !held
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
