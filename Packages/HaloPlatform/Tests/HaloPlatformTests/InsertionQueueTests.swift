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

    // MARK: Waiting for the queue to drain (Halo quitting, round 3)

    @Test func aFreeQueueIsFreeAtOnce() async {
        #expect(await InsertionQueue().waitUntilFree(limit: .seconds(3)))
    }

    /// Free once the last job leaves, waiters included: a job handed the turn keeps the queue busy.
    @Test func theWaitEndsWhenTheLastJobLeaves() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.undo))
        let next = Task { @MainActor in await queue.enter(.dictation) }
        for _ in 0..<100 where queue.queued == 0 { await Task.yield() }
        var free: Bool?
        let wait = Task { @MainActor in free = await queue.waitUntilFree(limit: .seconds(30)) }
        for _ in 0..<20 { await Task.yield() }
        queue.leave()
        await next.value
        for _ in 0..<20 { await Task.yield() }
        #expect(free == nil, "free while the dictation holds the turn")
        queue.leave()
        await wait.value
        #expect(free == true)
    }

    /// A job that never leaves: the wait gives up at its limit.
    @Test func theWaitGivesUpAtItsLimit() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.replace))
        #expect(await queue.waitUntilFree(limit: .milliseconds(20)) == false)
        #expect(queue.isBusy)
        queue.leave()
    }

    /// `waitUntilOpen()` returns at once while nothing refuses, and when the refusal is lifted otherwise, each waiter
    /// once (round 7).
    @Test func theOpenWaitEndsWhenTheRefusalIsLifted() async {
        let queue = InsertionQueue()
        await queue.waitUntilOpen()
        queue.refusesInsertions = true
        var opened = 0
        let first = Task { @MainActor in
            await queue.waitUntilOpen()
            opened += 1
        }
        let second = Task { @MainActor in
            await queue.waitUntilOpen()
            opened += 1
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(opened == 0)
        queue.refusesInsertions = true
        for _ in 0..<20 { await Task.yield() }
        #expect(opened == 0, "setting the refusal again opens nothing")
        queue.refusesInsertions = false
        await first.value
        await second.value
        #expect(opened == 2)
    }
}
