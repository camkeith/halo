import AppKit
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// Audit round 4 (run role), adopted by the builder: the quit flush, the copy-again check and the queue's free wait and
/// hold log.
@MainActor
struct AuditQuitAttackTests {
    static let text = "hey jon"

    /// Records which snapshot each restore put back (its changeCount), over the shared fake clipboard.
    @MainActor final class RecordingPasteboard: PasteboardWriting {
        let inner: FakePasteboard
        var restored: [Int] = []
        init(world: World) { inner = FakePasteboard(world: world) }
        var accessBehavior: PasteboardAccess {
            get { inner.accessBehavior }
            set { inner.accessBehavior = newValue }
        }
        var changeCount: Int { inner.changeCount }
        var promiseServed: Bool { inner.promiseServed }
        func writePromise(_ text: String) -> PasteboardWriteResult { inner.writePromise(text) }
        func writePlain(_ text: String, markers: Bool, dictated: Bool) -> PasteboardWriteResult {
            inner.writePlain(text, markers: markers, dictated: dictated)
        }
        func restore(_ snapshot: ClipboardSnapshot) -> Bool {
            restored.append(snapshot.changeCount)
            return inner.restore(snapshot)
        }
    }

    /// The first start copies the clipboard as it is; later starts copy it, or are too large.
    final class SequenceSnapshotter: ClipboardSnapshotting {
        let world: World
        let laterTooLarge: Bool
        let starts = Mutex(0)
        init(world: World, laterTooLarge: Bool) {
            self.world = world
            self.laterTooLarge = laterTooLarge
        }
        func start() -> PendingSnapshot {
            let n = starts.withLock { value -> Int in
                value += 1
                return value
            }
            let pending = PendingSnapshot()
            if n > 1, laterTooLarge {
                pending.finish(nil)
            } else {
                pending.finish(
                    ClipboardSnapshot(
                        changeCount: world.snapshot.changeCount,
                        items: [[.init(type: "public.utf8-plain-text", data: Data("user".utf8))]]))
            }
            return pending
        }
    }

    private func inserter(
        _ world: World, pasteboard: any PasteboardWriting, snapshotter: any ClipboardSnapshotting,
        clock: (any InsertionClock)? = nil, major: Int = 26
    ) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: pasteboard, snapshotter: snapshotter, poster: world.makePoster(),
            clock: clock ?? world.clock, scope: { .full }, trusted: { _ in true }, pasteKey: { 9 },
            inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: 1, patchVersion: 0))
    }

    private func copyDuringTheModifierWait(_ world: World, also: (@Sendable () -> Void)? = nil) {
        world.update { $0.heldPolls = 2 }
        world.setModifierPoll { [world] in
            world.setModifierPoll(nil)
            world.update {
                $0.clip = .userCopy
                $0.changeCount += 1
            }
            also?()
        }
    }

    // MARK: Copy again before the write

    /// The restore puts back the copy taken after the person's copy, not the key-down one.
    @Test func auditCopyAgainRestoresTheNewestCopy() async {
        let world = World()
        let pasteboard = RecordingPasteboard(world: world)
        let before = world.snapshot.changeCount
        copyDuringTheModifierWait(world)
        let result = await inserter(
            world, pasteboard: pasteboard, snapshotter: SequenceSnapshotter(world: world, laterTooLarge: false)
        ).insert(Self.text, into: fakeTarget(.web))
        #expect(result.restore == .restored)
        #expect(pasteboard.restored == [before + 1], "restored the copy of changeCount \(pasteboard.restored)")
    }

    /// No copy meanwhile: one snapshot only, so the hot path gains no second read.
    @Test func auditNoCopyTakesNoSecondSnapshot() async {
        let world = World()
        let snapshotter = SequenceSnapshotter(world: world, laterTooLarge: false)
        world.update { $0.heldPolls = 2 }
        let result = await inserter(world, pasteboard: FakePasteboard(world: world), snapshotter: snapshotter)
            .insert(Self.text, into: fakeTarget(.web))
        #expect(result.restore == .restored)
        #expect(snapshotter.starts.withLock { $0 } == 1)
    }

    /// Undo's borrowed paste: the new copy cannot be taken, so Undo writes nothing and the person's copy stays.
    @Test func auditCopyAgainTooLargeStopsABorrowBeforeItsWrite() async {
        let world = World()
        copyDuringTheModifierWait(world)
        let writer = inserter(
            world, pasteboard: FakePasteboard(world: world),
            snapshotter: SequenceSnapshotter(world: world, laterTooLarge: true))
        let result = await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedLarge)
        #expect(world.snapshot.clip == .userCopy)
        #expect(world.snapshot.chordAt == nil)
        #expect(writer.settlePendingRestore() == nil)
    }

    /// The same when the clipboard setting turned off during the wait: `skippedPolicy`, nothing written.
    @Test func auditCopyAgainWithTheSettingOffStopsABorrow() async {
        let world = World()
        let pasteboard = RecordingPasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        let flip = Mutex(false)
        copyDuringTheModifierWait(world) { flip.withLock { $0 = true } }
        let writer = inserter(
            world, pasteboard: pasteboard, snapshotter: SequenceSnapshotter(world: world, laterTooLarge: false),
            major: 27)
        // The flag is read on the main actor between the poll and the check: flip the setting there.
        let flipper = Task { @MainActor in
            while !flip.withLock({ $0 }) { await Task.yield() }
            pasteboard.accessBehavior = .ask
        }
        let result = await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        _ = await flipper.value
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedPolicy)
        #expect(world.snapshot.clip == .userCopy)
        #expect(world.snapshot.chordAt == nil)
    }

    // MARK: The quit flush at each step

    /// Quit before Halo's write (during the modifier wait): nothing pending, nothing touched.
    @Test func auditQuitBeforeTheWriteChangesNothing() async {
        let world = World()
        world.update { $0.heldPolls = 50 }
        let writer = inserter(
            world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world))
        let job = Task { await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true) }
        #expect(await eventually { world.snapshot.flagCalls >= 1 })
        #expect(world.snapshot.clip == .user)
        #expect(writer.settlePendingRestore() == nil)
        #expect(world.snapshot.clip == .user && world.snapshot.restores == 0)
        _ = await job.value
    }

    /// The person copied something after Halo's write, inside Undo's second look, then quit: their copy stays, and the
    /// flush neither restores over it nor clears it.
    @Test func auditQuitAfterThePersonCopiedLeavesTheirCopy() async {
        let world = World()
        world.update { $0.keyLanding = .ignores }
        let clock = InsertionQuitTests.ParkingClock(world.clock, holds: true)
        let writer = inserter(
            world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world), clock: clock)
        let undo = Task { await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true) }
        #expect(await eventually(limit: InsertionQuitTests.parkLimit) { clock.isParked })
        world.update {
            $0.clip = .userCopy
            $0.changeCount += 1
        }
        #expect(writer.settlePendingRestore() == .skippedChanged)
        #expect(world.snapshot.clip == .userCopy && world.snapshot.restores == 0)
        clock.release()
        _ = await undo.value
        #expect(world.snapshot.clip == .userCopy)
    }

    /// A borrow stopped between its promise and its chord settles itself: nothing is left pending for the quit.
    @Test func auditAStoppedBorrowLeavesNothingPending() async {
        let world = World()
        let stop = AuditQueueAttackTests.StopFlag()
        let pasteboard = AuditQueueAttackTests.FlipPasteboard(world: world, stop: stop, flipsPolicy: false)
        let writer = inserter(world, pasteboard: pasteboard, snapshotter: FakeSnapshotter(world: world), major: 27)
        let result = await writer.insert(
            Self.text, into: fakeTarget(.web), proceed: { !stop.isSet }, returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(writer.settlePendingRestore() == nil)
    }

    /// A quit flush twice, or after the restore ran: the second does nothing.
    @Test func auditTheFlushRunsOnce() async {
        let world = World()
        world.update { $0.readable = false }
        let clock = InsertionQuitTests.ParkingClock(world.clock, holds: true)
        let writer = inserter(
            world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world), clock: clock)
        let job = Task { await writer.insert(Self.text, into: fakeTarget(.web)) }
        #expect(await eventually(limit: InsertionQuitTests.parkLimit) { clock.isParked })
        #expect(writer.settlePendingRestore() == .restored)
        #expect(writer.settlePendingRestore() == nil)
        clock.release()
        _ = await job.value
        #expect(world.snapshot.restores == 1)
    }

    // MARK: The queue's free wait

    @Test func auditAFreeQueueIsFreeAtOnce() async {
        let queue = InsertionQueue()
        #expect(await queue.waitUntilFree(limit: .seconds(60)))
    }

    /// A hand-over keeps the queue busy: the wait ends only after the last job leaves.
    @Test func auditTheWaitOutlastsAHandOver() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.dictation))
        var order: [String] = []
        let second = Task { @MainActor in
            await queue.enter(.replace)
            order.append("replace")
        }
        #expect(await eventually { queue.queued == 1 })
        let wait = Task { @MainActor in
            let free = await queue.waitUntilFree(limit: .seconds(60))
            order.append("free \(free)")
        }
        for _ in 0..<10 { await Task.yield() }
        queue.leave()
        _ = await second.value
        for _ in 0..<20 { await Task.yield() }
        #expect(order == ["replace"], "\(order)")
        #expect(queue.isBusy)
        queue.leave()
        _ = await wait.value
        #expect(order == ["replace", "free true"])
    }

    /// Two quit waits both end; a wait that timed out is not resumed again by a later leave.
    @Test func auditTwoWaitsAndATimeout() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.undo))
        let timedOut = await queue.waitUntilFree(limit: .milliseconds(10))
        #expect(!timedOut)
        let a = Task { @MainActor in await queue.waitUntilFree(limit: .seconds(60)) }
        let b = Task { @MainActor in await queue.waitUntilFree(limit: .seconds(60)) }
        for _ in 0..<10 { await Task.yield() }
        queue.leave()
        #expect(await a.value)
        #expect(await b.value)
        #expect(!queue.isBusy)
    }

    // MARK: The hold log line

    /// Logged only over 5 s, with the job that held it, timed from its own turn (not from when it asked).
    @Test func auditTheHoldLineTimesEachJobFromItsTurn() async {
        final class Box {
            var now = Duration.zero
            var lines: [String] = []
        }
        let box = Box()
        let queue = InsertionQueue(now: { box.now }, log: { box.lines.append($0) })
        #expect(queue.tryEnter(.dictation))
        let waiter = Task { @MainActor in await queue.enter(.undo) }
        #expect(await eventually { queue.queued == 1 })
        box.now = .seconds(5)
        queue.leave()
        _ = await waiter.value
        #expect(box.lines.isEmpty, "exactly 5 s is not over the limit: \(box.lines)")
        box.now = .seconds(9)
        queue.leave()
        #expect(box.lines.isEmpty, "the undo held 4 s from its turn: \(box.lines)")
        #expect(queue.tryEnter(.pasteLast))
        box.now = .milliseconds(14_001)
        queue.leave()
        #expect(box.lines == ["insertion queue held ms=5001 job=pasteLast"])
    }
}
