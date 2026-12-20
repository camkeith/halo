/// One insertion at a time between a voice command and a dictation (add-voice-commands slice 2, audit note 1). A voice
/// command holds the gate while it writes into another app, and a dictation about to write waits for it, so the two
/// never share the clipboard or the field. The command side waits for a dictation being written on its own
/// (`AppCommandTarget.dictationBusy`).
///
/// Main actor only. `isHeld` is a stored read with no await, hop or allocation, so a dictation with no command writing
/// takes its path as before.
@MainActor public final class InsertionGate {
    private var holders = 0
    private var nextWaiter = 0
    private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]

    /// How many times a dictation asked (`isHeld`), and how many of those waited: lets a test pin the hot path.
    public private(set) var checks = 0
    public private(set) var waits = 0

    public init() {}

    /// Whether a command is writing now. Counted in `checks`.
    public var isHeld: Bool {
        checks += 1
        return holders > 0
    }

    /// A dictation waiting now (tests).
    public var waiting: Int { waiters.count }

    /// A command starts writing. Each `hold` needs one `release`.
    public func hold() { holders += 1 }

    /// The command finished writing: when no other holds the gate, every waiter goes on.
    public func release() {
        guard holders > 0 else { return }
        holders -= 1
        guard holders == 0 else { return }
        let resumed = waiters
        waiters = [:]
        for continuation in resumed.values { continuation.resume(returning: true) }
    }

    /// Waits until the gate is released, at most `limit` (measured by `sleep`). True when it was released, false when
    /// the limit ran out first. Returns at once when nothing holds the gate.
    public func waitForRelease(limit: Duration, sleep: @escaping @Sendable (Duration) async -> Void) async -> Bool {
        guard holders > 0 else { return true }
        waits += 1
        let id = nextWaiter
        nextWaiter += 1
        let timeout = Task { [weak self] in
            await sleep(limit)
            self?.resume(id, released: false)
        }
        let released = await withCheckedContinuation { waiters[id] = $0 }
        timeout.cancel()
        return released
    }

    private func resume(_ id: Int, released: Bool) {
        waiters.removeValue(forKey: id)?.resume(returning: released)
    }
}
