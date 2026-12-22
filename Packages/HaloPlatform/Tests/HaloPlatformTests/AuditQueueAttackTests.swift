import AppKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// Round 3 run-audit attacks on the insertion queue (add-voice-commands slice 2), adopted by the builder: cancel, sleep
/// and Paste Last while a dictation waits its turn, many jobs in line, the hot path (`auditNothingAheadAddsNoTargetRead`
/// kills mutant DQ4b), and a borrowed promise stopped before its chord.
@MainActor
struct AuditQueueAttackTests {
    private let history = DictationControllerTests.HistoryTexts()
    private let rig: DictationRig
    private var controller: DictationController { rig.controller }
    private var queue: InsertionQueue { rig.inserter.queue }

    init() {
        rig = DictationRig(history: history.sink)
    }

    private func dictate() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
    }

    // MARK: Dictation behind a job

    /// Esc while the dictation waits its turn: nothing is written when the turn comes, and the queue is free after.
    @Test func auditEscDuringTheWaitWritesNothing() async {
        controller.startListening()
        #expect(queue.tryEnter(.dictation))
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        controller.cancelFromMenu()
        queue.leave()
        #expect(await eventually { !queue.isBusy })
        for _ in 0..<50 { await Task.yield() }
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.events.isEmpty, "a cancelled dictation posted keys")
        #expect(rig.world.snapshot.clip == .user)
    }

    /// Sleep while the dictation waits its turn. Documents today's behavior: the machine's `.sleep` ends only the active
    /// session, so a finalizing dictation still writes when its turn comes, as it did before the queue (audit round 3,
    /// note 10: not a regression, no change asked).
    @Test func auditSleepDuringTheWaitStillWritesAsBeforeTheQueue() async {
        controller.startListening()
        #expect(queue.tryEnter(.dictation))
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        controller.systemWillSleep()
        queue.leave()
        #expect(await eventually { !queue.isBusy })
        for _ in 0..<50 { await Task.yield() }
        #expect(await eventually { rig.world.snapshot.value.value == "Hi hello there" })
    }

    /// Paste Last chosen while a dictation waits behind a command: the dictation goes first, then Paste Last, each
    /// once.
    @Test func auditPasteLastBehindAWaitingDictationGoesAfterIt() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        #expect(queue.tryEnter(.dictation))
        rig.speech.setDefaultText("second words")
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        controller.pasteLast()
        for _ in 0..<50 { await Task.yield() }
        #expect(queue.queued == 1, "Paste Last jumped into the queue past insertionTail")
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        queue.leave()
        #expect(await eventually { controller.pendingPasteCount == 0 && !queue.isBusy })
        #expect(await eventually { rig.world.snapshot.value.value.hasSuffix("hello there") })
        let value = rig.world.snapshot.value.value
        #expect(value.hasPrefix("Hi hello there"))
        #expect(value.components(separatedBy: "second words").count - 1 <= 1, "written twice: \(value)")
    }

    /// Many jobs: a dictation third in a line of five goes after the two before it and before the two after it, and
    /// every job runs exactly once in arrival order.
    @Test func auditManyJobsKeepTheirOrderAroundADictation() async {
        controller.startListening()
        #expect(queue.tryEnter(.dictation))
        var order: [String] = []
        var jobs: [Task<Void, Never>] = []
        for name in ["a", "b"] {
            jobs.append(
                Task { @MainActor in
                    await queue.enter(.replace)
                    order.append(name + ":" + rig.world.snapshot.value.value)
                    queue.leave()
                })
            #expect(await eventually { queue.queued == order.count + jobs.count })
        }
        await dictate()
        #expect(await eventually { queue.queued == 3 })
        for name in ["c", "d"] {
            let before = queue.queued
            jobs.append(
                Task { @MainActor in
                    await queue.enter(.replace)
                    order.append(name + ":" + rig.world.snapshot.value.value)
                    queue.leave()
                })
            #expect(await eventually { queue.queued == before + 1 })
        }
        queue.leave()
        for job in jobs { await job.value }
        #expect(order == ["a:Hi ", "b:Hi ", "c:Hi hello there", "d:Hi hello there"])
        #expect(await eventually { !queue.isBusy && queue.queued == 0 })
    }

    /// 200 plain jobs: first in, first out, each once.
    @Test func auditTwoHundredJobsRunInArrivalOrder() async {
        #expect(queue.tryEnter(.dictation))
        var order: [Int] = []
        var jobs: [Task<Void, Never>] = []
        for index in 0..<200 {
            jobs.append(
                Task { @MainActor in
                    await queue.enter(.replace)
                    order.append(index)
                    queue.leave()
                })
            #expect(await eventually { queue.queued == index + 1 })
        }
        queue.leave()
        for job in jobs { await job.value }
        #expect(order == Array(0..<200))
        #expect(!queue.isBusy && queue.queued == 0)
    }

    /// With nothing ahead the dictation reads its target exactly as often as with no queue at all: the wait's re-read
    /// is only for a dictation that waited (latency).
    @Test func auditNothingAheadAddsNoTargetRead() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        let reads = rig.ax.targetReads
        #expect(queue.waits == 0)
        #expect(reads == 3, "target reads \(reads)")
    }

    // MARK: Borrowed promise stopped before the chord

    /// A pasteboard that, at the promise write, flips the clipboard setting to Ask and stops the insertion, as a retire
    /// arriving between the promise and the chord while the setting changes.
    final class StopFlag: Sendable {
        let value = Mutex(false)
        func set() { value.withLock { $0 = true } }
        var isSet: Bool { value.withLock { $0 } }
    }

    @MainActor final class FlipPasteboard: PasteboardWriting {
        let inner: FakePasteboard
        let stop: StopFlag
        let flipsPolicy: Bool
        init(world: World, stop: StopFlag, flipsPolicy: Bool) {
            inner = FakePasteboard(world: world)
            inner.accessBehavior = .alwaysAllow
            self.stop = stop
            self.flipsPolicy = flipsPolicy
        }
        var accessBehavior: PasteboardAccess { inner.accessBehavior }
        var changeCount: Int { inner.changeCount }
        var promiseServed: Bool { inner.promiseServed }
        func writePromise(_ text: String) -> PasteboardWriteResult {
            let result = inner.writePromise(text)
            stop.set()
            if flipsPolicy { inner.accessBehavior = .ask }
            return result
        }
        func writePlain(_ text: String, markers: Bool, dictated: Bool) -> PasteboardWriteResult {
            inner.writePlain(text, markers: markers, dictated: dictated)
        }
        func restore(_ snapshot: ClipboardSnapshot) -> Bool { inner.restore(snapshot) }
    }

    private func borrowedStop(flipsPolicy: Bool) async -> (InsertionResult, Clip) {
        let world = World()
        let stop = StopFlag()
        let pasteboard = FlipPasteboard(world: world, stop: stop, flipsPolicy: flipsPolicy)
        let writer = TextInserter(
            accessibility: world, pasteboard: pasteboard, snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock, scope: { .full }, trusted: { _ in true },
            pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 0))
        let result = await writer.insert(
            "hey jon", into: fakeTarget(.web), proceed: { !stop.isSet }, returnsClipboard: true)
        return (result, world.snapshot.clip)
    }

    /// Stopped between the promise and the chord: the original goes back off the clipboard.
    @Test func auditABorrowStoppedAfterItsPromiseGivesTheClipboardBack() async {
        let (result, clip) = await borrowedStop(flipsPolicy: false)
        #expect(result.outcome == .cancelled)
        #expect(clip != .promise("hey jon"), "the original stayed on the clipboard: \(result.restore)")
    }

    /// The same with the setting changed meanwhile: the borrowed original must still not stay on the clipboard, and the
    /// result must say the clipboard was not put back (build note 95).
    @Test func auditABorrowStoppedAfterItsPromiseWithThePolicyChangedClearsTheOriginal() async {
        let (result, clip) = await borrowedStop(flipsPolicy: true)
        #expect(result.outcome == .cancelled)
        #expect(clip != .promise("hey jon"), "the original stayed on the clipboard: \(result.restore)")
        #expect(result.clipboardNotRestored, "restore \(result.restore)")
    }
}
