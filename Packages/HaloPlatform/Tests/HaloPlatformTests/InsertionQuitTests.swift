import AppKit
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// Round 3 (add-voice-commands slice 2): Halo quitting inside a paste's restore window, the borrowed paths the audit's
/// mutants TI4 and TI12 found unpinned, and a copy made between the snapshot and Halo's write.
@MainActor
struct InsertionQuitTests {
    static let text = "hey jon"
    /// How long a test waits for the inserter to reach the parked clock. It returns as soon as it does; the long limit
    /// keeps a heavily loaded Mac from failing the wait (round 7 chore).
    static let parkLimit: Duration = .seconds(30)
    let world = World()

    /// A clock that stops at the first long wait (the 1 s second look or the unverified restore) until released, and
    /// can act there, as the person quitting Halo or changing the clipboard setting would.
    final class ParkingClock: InsertionClock {
        private struct Parking {
            var parked = false
            var released = false
            var waiter: CheckedContinuation<Void, Never>?
        }

        let base: FakeClock
        let holds: Bool
        let onPark: (@MainActor @Sendable () -> Void)?
        private let state = Mutex(Parking())

        init(_ base: FakeClock, holds: Bool, onPark: (@MainActor @Sendable () -> Void)? = nil) {
            self.base = base
            self.holds = holds
            self.onPark = onPark
        }

        var now: Duration { base.now }
        var isParked: Bool { state.withLock { $0.parked } }

        func sleep(for duration: Duration) async {
            if duration >= .milliseconds(500) {
                if let onPark { await MainActor.run { onPark() } }
                if holds {
                    await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                        let now = state.withLock { parking -> Bool in
                            if parking.released { return true }
                            parking.waiter = waiter
                            parking.parked = true
                            return false
                        }
                        if now { waiter.resume() }
                    }
                }
            }
            await base.sleep(for: duration)
        }

        func release() {
            let waiter = state.withLock { parking -> CheckedContinuation<Void, Never>? in
                parking.released = true
                defer { parking.waiter = nil }
                return parking.waiter
            }
            waiter?.resume()
        }
    }

    private func inserter(
        clock: any InsertionClock, pasteboard: (any PasteboardWriting)? = nil,
        snapshotter: (any ClipboardSnapshotting)? = nil,
        major: Int = 26
    ) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: pasteboard ?? FakePasteboard(world: world),
            snapshotter: snapshotter ?? FakeSnapshotter(world: world), poster: world.makePoster(), clock: clock,
            scope: { .full }, trusted: { _ in true }, pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: 1, patchVersion: 0))
    }

    // MARK: Quitting inside the restore window (blocker 1)

    /// Quit while Undo's paste waits for its second look: the flush puts the earlier clipboard back at once, and the
    /// waiting paste finds the clipboard no longer Halo's and leaves it.
    @Test func quittingDuringABorrowedPastesWaitPutsTheClipboardBack() async {
        world.update { $0.keyLanding = .ignores }
        let clock = ParkingClock(world.clock, holds: true)
        let writer = inserter(clock: clock)
        let undo = Task { await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true) }
        #expect(await eventually(limit: Self.parkLimit) { clock.isParked })
        #expect(world.snapshot.clip == .promise(Self.text))
        #expect(writer.settlePendingRestore() == .restored)
        #expect(world.snapshot.clip == .restored)
        clock.release()
        let result = await undo.value
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .restored && world.snapshot.restores == 1)
        #expect(writer.settlePendingRestore() == nil)
    }

    /// The same after the clipboard setting changed: the flush cannot put the clipboard back, so it clears the
    /// original rather than leave it for AppKit to hand out as Halo exits.
    @Test func quittingAfterTheSettingChangedClearsTheBorrowedOriginal() async {
        world.update { $0.keyLanding = .ignores }
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        let clock = ParkingClock(world.clock, holds: true) { pasteboard.accessBehavior = .ask }
        let writer = inserter(clock: clock, pasteboard: pasteboard, major: 27)
        let undo = Task { await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true) }
        #expect(await eventually(limit: Self.parkLimit) { clock.isParked })
        #expect(writer.settlePendingRestore() == .skippedPolicy)
        #expect(world.snapshot.clip == .cleared)
        clock.release()
        _ = await undo.value
        #expect(world.snapshot.clip == .cleared)
    }

    /// A dictation's unverified restore waits 1 s after the chord; a quit in that second puts the clipboard back too
    /// (D8), and the restore that follows finds it changed.
    @Test func quittingDuringADictationsUnverifiedRestorePutsTheClipboardBack() async {
        world.update { $0.readable = false }
        let clock = ParkingClock(world.clock, holds: true)
        let writer = inserter(clock: clock)
        let dictation = Task { await writer.insert(Self.text, into: fakeTarget(.web)) }
        #expect(await eventually(limit: Self.parkLimit) { clock.isParked })
        #expect(writer.settlePendingRestore() == .restored)
        clock.release()
        let result = await dictation.value
        #expect(result.outcome == .inserted(.unverified))
        #expect(result.restore == .skippedChanged)
        #expect(world.snapshot.restores == 1)
    }

    /// Nothing pending after an insertion has finished: a quit then changes nothing.
    @Test func afterTheRestoreNothingIsPending() async {
        let writer = inserter(clock: world.clock)
        let result = await writer.insert(Self.text, into: fakeTarget(.web))
        #expect(result.restore == .restored)
        #expect(writer.settlePendingRestore() == nil)
        #expect(world.snapshot.restores == 1)
    }

    /// Words a failed paste leaves on the clipboard on purpose (`kept`) are not pending: a quit leaves them.
    @Test func keptWordsAreNotPutBackAtQuit() async {
        world.update { $0.keyLanding = .ignores }
        let writer = inserter(clock: world.clock)
        let result = await writer.insert(Self.text, into: fakeTarget(.web))
        #expect(result.restore == .kept)
        #expect(writer.settlePendingRestore() == nil)
        #expect(world.snapshot.clip == .promise(Self.text))
    }

    // MARK: Mutants the audit found unpinned

    /// TI4: Undo's paste is never seen, and the setting changes after the chord: the second look's restore is refused,
    /// so the original is cleared and the result says the clipboard was not put back.
    @Test func aSettingChangedDuringTheSecondLookClearsTheOriginal() async {
        world.update { $0.keyLanding = .ignores }
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        let clock = ParkingClock(world.clock, holds: false) { pasteboard.accessBehavior = .ask }
        let result = await inserter(clock: clock, pasteboard: pasteboard, major: 27).insert(
            Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedPolicy)
        #expect(result.clipboardNotRestored)
        #expect(world.snapshot.clip == .cleared)
    }

    /// TI12: a dictation's paste cancelled after its chord keeps its read-back at the normal pace: the app that shows
    /// the words 100 ms later is seen (verified, not copied), and the field is not polled faster than every 10 ms.
    @Test func aPasteCancelledAfterItsChordKeepsItsReadBackPace() async {
        world.update { $0.keyLanding = .late(.milliseconds(100)) }
        let clock = AuditBorrowAttackTests.CancelAfterChordClock(world.clock, world: world)
        let writer = inserter(clock: clock)
        let dictation = Task { await writer.insert(Self.text, into: fakeTarget(.web)) }
        clock.cancel.withLock { $0 = { dictation.cancel() } }
        let result = await dictation.value
        #expect(dictation.isCancelled)
        #expect(result.outcome == .inserted(.verified))
        #expect(world.snapshot.readBacks <= 15, "read-backs \(world.snapshot.readBacks)")
    }

    // MARK: A copy between the snapshot and the write (note 5)

    /// The person copies something while Halo waits for the modifiers: Halo copies the clipboard again before its
    /// write, so the restore puts back what was copied last.
    @Test func aCopyDuringTheModifierWaitIsCopiedAgain() async {
        world.update { $0.heldPolls = 2 }
        world.setModifierPoll { [world] in
            world.setModifierPoll(nil)
            world.update {
                $0.clip = .userCopy
                $0.changeCount += 1
            }
        }
        let snapshotter = FakeSnapshotter(world: world)
        let pasteboard = AuditQuitAttackTests.RecordingPasteboard(world: world)
        let copied = world.snapshot.changeCount + 1
        let result = await inserter(clock: world.clock, pasteboard: pasteboard, snapshotter: snapshotter).insert(
            Self.text, into: fakeTarget(.web))
        #expect(result.outcome == .inserted(.verified))
        #expect(snapshotter.startCount == 2)
        #expect(result.restore == .restored)
        #expect(pasteboard.restored == [copied], "restored the copy of changeCount \(pasteboard.restored)")
    }

    /// Copies the clipboard as it is at each start, and acts at the given start after reading its changeCount (a copy
    /// landing, or a retire, while the clipboard is being copied).
    final class ActingSnapshotter: ClipboardSnapshotting {
        let world: World
        let at: Int
        let act: @Sendable () -> Void
        let starts = Mutex(0)
        init(world: World, at: Int, act: @escaping @Sendable () -> Void) {
            self.world = world
            self.at = at
            self.act = act
        }
        func start() -> PendingSnapshot {
            let start = starts.withLock { value -> Int in
                value += 1
                return value
            }
            let pending = PendingSnapshot()
            let count = world.snapshot.changeCount
            if start == at { act() }
            pending.finish(
                ClipboardSnapshot(
                    changeCount: count, items: [[.init(type: "public.utf8-plain-text", data: Data("user".utf8))]]))
            return pending
        }
    }

    /// A second copy lands while Halo copies the first one: the clipboard is checked once more, so the restore puts
    /// back the newest copy (round 4, note 8).
    @Test func aCopyDuringTheCopyAgainIsCopiedOnceMore() async {
        world.update { $0.heldPolls = 2 }
        world.setModifierPoll { [world] in
            world.setModifierPoll(nil)
            world.update {
                $0.clip = .userCopy
                $0.changeCount += 1
            }
        }
        let snapshotter = ActingSnapshotter(world: world, at: 2) { [world] in
            world.update { $0.changeCount += 1 }
        }
        let newest = world.snapshot.changeCount + 2
        let pasteboard = AuditQuitAttackTests.RecordingPasteboard(world: world)
        let result = await inserter(clock: world.clock, pasteboard: pasteboard, snapshotter: snapshotter).insert(
            Self.text, into: fakeTarget(.web))
        #expect(result.restore == .restored)
        #expect(snapshotter.starts.withLock { $0 } == 3)
        #expect(pasteboard.restored == [newest], "restored the copy of changeCount \(pasteboard.restored)")
    }

    /// C6: a retire while the clipboard is copied again stops the insertion before Halo's write.
    @Test func aRetireDuringTheCopyAgainWritesNothing() async {
        world.update { $0.heldPolls = 2 }
        world.setModifierPoll { [world] in
            world.setModifierPoll(nil)
            world.update {
                $0.clip = .userCopy
                $0.changeCount += 1
            }
        }
        let stop = AuditQueueAttackTests.StopFlag()
        let snapshotter = ActingSnapshotter(world: world, at: 2) { stop.set() }
        let writer = inserter(clock: world.clock, snapshotter: snapshotter)
        let result = await writer.insert(
            Self.text, into: fakeTarget(.web), proceed: { !stop.isSet }, returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .userCopy)
        #expect(world.snapshot.chordAt == nil)
        #expect(writer.settlePendingRestore() == nil)
    }

    // MARK: A dictation's words stay (D8; round 4, mutants T7 and S3)

    /// The quit flush cannot restore a dictation's clipboard (the setting changed): the words stay, as after any restore
    /// Halo could not make; only borrowed text is cleared.
    @Test func theQuitFlushLeavesADictationsWords() async {
        world.update { $0.readable = false }
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        let clock = ParkingClock(world.clock, holds: true) { pasteboard.accessBehavior = .ask }
        let writer = inserter(clock: clock, pasteboard: pasteboard, major: 27)
        let dictation = Task { await writer.insert(Self.text, into: fakeTarget(.web)) }
        #expect(await eventually(limit: Self.parkLimit) { clock.isParked })
        #expect(writer.settlePendingRestore() == .skippedPolicy)
        #expect(world.snapshot.clip == .promise(Self.text))
        clock.release()
        _ = await dictation.value
        #expect(world.snapshot.clip == .promise(Self.text))
    }

    /// A dictation stopped between its promise and its chord with the setting changed keeps its words on the clipboard
    /// and says the clipboard was not put back.
    @Test func aDictationStoppedAfterItsPromiseKeepsItsWords() async {
        let stop = AuditQueueAttackTests.StopFlag()
        let pasteboard = AuditQueueAttackTests.FlipPasteboard(world: world, stop: stop, flipsPolicy: true)
        let result = await inserter(clock: world.clock, pasteboard: pasteboard, major: 27).insert(
            Self.text, into: fakeTarget(.web), proceed: { !stop.isSet })
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedPolicy)
        #expect(result.clipboardNotRestored)
        #expect(world.snapshot.clip == .promise(Self.text))
    }

    // MARK: Refused while quitting (round 4, note 4)

    /// While Halo's quit waits for the queue, an insertion that has not begun writes nothing; its words wait for Paste
    /// Last (round 7).
    @Test func aQuitWaitRefusesANewInsertion() async {
        let writer = inserter(clock: world.clock)
        writer.queue.refusesInsertions = true
        let result = await writer.insert(Self.text, into: fakeTarget(.web))
        #expect(result.outcome == .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(world.snapshot.clip == .user && world.snapshot.events.isEmpty)
        #expect(writer.settlePendingRestore() == nil)
        writer.queue.refusesInsertions = false
        #expect(await writer.insert(Self.text, into: fakeTarget(.web)).outcome == .inserted(.verified))
    }
}
