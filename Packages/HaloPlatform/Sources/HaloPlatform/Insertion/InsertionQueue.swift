import Foundation
import HaloCore

/// Every write Halo makes into another app is one job on this queue (add-voice-commands slice 2, round 2): a
/// dictation's insert with its clipboard restore and its unverified tail, Paste Last, and a voice command's Replace and
/// Undo. A job starts only after the one before it has left, which is after its restore has finished or given up, so
/// two writers never share the clipboard or the field, and each snapshots the clipboard as it is when its turn comes.
///
/// Main actor, first in first out. `tryEnter(_:)` is a stored read and write with no await, hop or allocation, so a
/// dictation with nothing ahead of it writes as before. A job that waited reads its target again when its turn comes.
/// Nothing forces a job out, since that could break the order; a job that held the queue longer than `heldLogLimit`
/// is logged when it leaves, as codes only (`insertion queue held ms= job=`).
@MainActor public final class InsertionQueue {
    /// Which writer holds the queue, for the log line only.
    public enum Job: String, Sendable {
        case dictation, pasteLast, replace, undo
    }

    /// A job that held the queue longer than this is logged when it leaves (round 3 note on doubt d).
    public static let heldLogLimit: Duration = .seconds(5)

    private var holder: Job?
    private var heldSince = Duration.zero
    private var waiting: [(job: Job, turn: CheckedContinuation<Void, Never>)] = []
    /// Callers of `waitUntilFree(limit:)`, resumed when the last job leaves or their limit passes.
    private var freeWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private let now: @MainActor () -> Duration
    private let log: @MainActor (String) -> Void

    /// How many jobs had to wait for their turn (tests).
    public private(set) var waits = 0
    /// Set while Halo's quit waits for the queue (round 4): an insertion that has not begun when its turn comes writes
    /// nothing (`TextInserter` answers `notInserted(.quitting)`), so a dictation started during the wait leaves no
    /// restore pending. The refused job waits in `waitForQuitCancel()`.
    public var refusesInsertions = false
    /// Jobs refused during Halo's quit, waiting for its answer.
    private var refusedWaiters: [CheckedContinuation<Void, Never>] = []
    /// Jobs refused during Halo's quit that wait for its answer now (tests).
    public var waitingForQuit: Int { refusedWaiters.count }
    /// Quits cancelled so far. A cancel is a click in Halo's alert, so Halo is in front afterwards: a dictation or
    /// Paste Last for another app that waited through one never goes into Halo (notes audit 2).
    public private(set) var quitsCancelled = 0

    /// `now` and `log` are for tests; by default the time is the continuous clock and the line goes to `HaloLog.app`.
    public init(now: (@MainActor () -> Duration)? = nil, log: (@MainActor (String) -> Void)? = nil) {
        let origin = ContinuousClock.now
        self.now = now ?? { ContinuousClock.now - origin }
        self.log = log ?? { HaloLog.app.notice("\($0, privacy: .public)") }
    }

    /// A job holds the queue now.
    public var isBusy: Bool { holder != nil }
    /// Jobs waiting for their turn now (tests).
    public var queued: Int { waiting.count }

    /// Takes the queue when it is free, with no suspension. False when a job holds it: call `enter(_:)`.
    public func tryEnter(_ job: Job) -> Bool {
        guard holder == nil else { return false }
        hold(job)
        return true
    }

    /// Takes the queue, after every job ahead of this one has left. Each `enter` needs one `leave`.
    public func enter(_ job: Job) async {
        if tryEnter(job) { return }
        waits += 1
        await withCheckedContinuation { waiting.append((job, $0)) }
    }

    /// The job is done, its restore included: the next job in line takes the queue, or it is free.
    public func leave() {
        guard let job = holder else { return }
        let held = now() - heldSince
        if held > Self.heldLogLimit { log(Self.heldLine(held, job: job)) }
        if waiting.isEmpty {
            holder = nil
            let free = freeWaiters
            freeWaiters = [:]
            for waiter in free.values { waiter.resume(returning: true) }
        } else {
            let next = waiting.removeFirst()
            hold(next.job)
            next.turn.resume()
        }
    }

    /// Waits until no job holds the queue and none waits, at most `limit` (Halo's quit waits so that a job's clipboard
    /// restore runs; round 3). True when the queue is free, false when the limit passed first.
    public func waitUntilFree(limit: Duration) async -> Bool {
        guard holder != nil else { return true }
        let id = UUID()
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            self?.freeWaiters.removeValue(forKey: id)?.resume(returning: false)
        }
        let free = await withCheckedContinuation { freeWaiters[id] = $0 }
        timer.cancel()
        return free
    }

    /// A job refused during Halo's quit waits here, after it left the queue, for the quit's answer: it returns when
    /// `quitCancelled()` runs. A quit that goes on ends Halo with the job still waiting, so its notice, panel or toast
    /// never shows, not even while Halo saves notes or asks its quit questions (notes audit 1, B1).
    public func waitForQuitCancel() async {
        await withCheckedContinuation { refusedWaiters.append($0) }
    }

    /// Halo's quit was cancelled: every job refused during it settles now. Halo calls it from the one place every
    /// quit answer passes through (the App's `QuitAfterInsertions`).
    public func quitCancelled() {
        quitsCancelled += 1
        let refused = refusedWaiters
        refusedWaiters = []
        for waiter in refused { waiter.resume() }
    }

    /// Codes only: the milliseconds and the kind of job, never a target, an app or text.
    nonisolated static func heldLine(_ held: Duration, job: Job) -> String {
        let parts = held.components
        let milliseconds = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
        return "insertion queue held ms=\(milliseconds) job=\(job.rawValue)"
    }

    private func hold(_ job: Job) {
        holder = job
        heldSince = now()
    }
}
