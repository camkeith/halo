/// Every write Halo makes into another app is one job on this queue (add-voice-commands slice 2, round 2): a
/// dictation's insert with its clipboard restore and its unverified tail, Paste Last, and a voice command's Replace and
/// Undo. A job starts only after the one before it has left, which is after its restore has finished or given up, so
/// two writers never share the clipboard or the field, and each snapshots the clipboard as it is when its turn comes.
///
/// Main actor, first in first out. `tryEnter()` is a stored read and write with no await, hop or allocation, so a
/// dictation with nothing ahead of it writes as before. A job that waited reads its target again when its turn comes.
@MainActor public final class InsertionQueue {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// How many jobs had to wait for their turn (tests).
    public private(set) var waits = 0

    public init() {}

    /// A job holds the queue now.
    public var isBusy: Bool { busy }
    /// Jobs waiting for their turn now (tests).
    public var queued: Int { waiting.count }

    /// Takes the queue when it is free, with no suspension. False when a job holds it: call `enter()`.
    public func tryEnter() -> Bool {
        guard !busy else { return false }
        busy = true
        return true
    }

    /// Takes the queue, after every job ahead of this one has left. Each `enter` needs one `leave`.
    public func enter() async {
        if tryEnter() { return }
        waits += 1
        await withCheckedContinuation { waiting.append($0) }
    }

    /// The job is done, its restore included: the next job in line takes the queue, or it is free.
    public func leave() {
        guard busy else { return }
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
