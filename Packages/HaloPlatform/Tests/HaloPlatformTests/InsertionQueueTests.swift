import Testing

@testable import HaloPlatform

/// The queue never forces a job out; a long hold is only logged, as codes (lead's note on doubt d, round 3).
@Suite @MainActor struct InsertionQueueTests {
    @MainActor final class Rig {
        var time = Duration.zero
        var lines: [String] = []
        lazy var queue = InsertionQueue(
            now: { [unowned self] in self.time }, log: { [unowned self] in self.lines.append($0) })
    }

    @Test func aHoldOverFiveSecondsIsLoggedWithItsKindOnly() {
        let rig = Rig()
        #expect(rig.queue.tryEnter(.replace))
        rig.time = .milliseconds(5_200)
        rig.queue.leave()
        #expect(rig.lines == ["insertion queue held ms=5200 job=replace"])
        #expect(!rig.queue.isBusy)
    }

    @Test func aShortHoldIsNotLogged() {
        let rig = Rig()
        #expect(rig.queue.tryEnter(.dictation))
        rig.time = InsertionQueue.heldLogLimit
        rig.queue.leave()
        #expect(rig.lines.isEmpty)
    }

    /// The next job's hold starts at its turn, not when it began to wait.
    @Test func eachJobIsTimedFromItsOwnTurn() async {
        let rig = Rig()
        let queue = rig.queue
        #expect(queue.tryEnter(.dictation))
        let undo = Task { @MainActor in await queue.enter(.undo) }
        for _ in 0..<100 where queue.queued == 0 { await Task.yield() }
        #expect(queue.queued == 1)
        rig.time = .seconds(4)
        queue.leave()
        await undo.value
        #expect(rig.lines.isEmpty && queue.isBusy)
        rig.time = .seconds(10)
        queue.leave()
        #expect(rig.lines == ["insertion queue held ms=6000 job=undo"])
        #expect(!queue.isBusy)
    }

    /// A long hold is never cut short: the queue stays with its job until it leaves.
    @Test func aLongHoldIsNeverForcedOut() async {
        let rig = Rig()
        let queue = rig.queue
        #expect(queue.tryEnter(.pasteLast))
        rig.time = .seconds(60)
        #expect(!queue.tryEnter(.dictation))
        #expect(queue.isBusy && rig.lines.isEmpty)
        queue.leave()
        #expect(rig.lines == ["insertion queue held ms=60000 job=pasteLast"])
    }
}
