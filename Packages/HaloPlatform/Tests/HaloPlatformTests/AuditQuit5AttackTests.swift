import AppKit
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// Audit round 5 (run role), adopted by the builder: the quit wait's refusal, the copy-again bound and the queue order during a quit.
@MainActor
struct AuditQuit5AttackTests {
    static let text = "hey jon"

    /// Copies the clipboard as it is at each start; from start `from` on, another app copies while Halo copies.
    final class BusySnapshotter: ClipboardSnapshotting {
        let world: World
        let from: Int
        let tooLargeAt: Int?
        let starts = Mutex(0)
        init(world: World, from: Int, tooLargeAt: Int? = nil) {
            self.world = world
            self.from = from
            self.tooLargeAt = tooLargeAt
        }
        func start() -> PendingSnapshot {
            let n = starts.withLock { value -> Int in
                value += 1
                return value
            }
            let pending = PendingSnapshot()
            let count = world.snapshot.changeCount
            if n >= from { world.update { $0.changeCount += 1 } }
            if n == tooLargeAt {
                pending.finish(nil)
            } else {
                pending.finish(
                    ClipboardSnapshot(
                        changeCount: count, items: [[.init(type: "public.utf8-plain-text", data: Data("user".utf8))]]))
            }
            return pending
        }
    }

    private func inserter(
        _ world: World, pasteboard: (any PasteboardWriting)? = nil, snapshotter: (any ClipboardSnapshotting)? = nil
    ) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: pasteboard ?? FakePasteboard(world: world),
            snapshotter: snapshotter ?? FakeSnapshotter(world: world), poster: world.makePoster(),
            clock: world.clock, scope: { .full }, trusted: { _ in true }, pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0))
    }

    private func copyDuringTheModifierWait(_ world: World) {
        world.update { $0.heldPolls = 2 }
        world.setModifierPoll { [world] in
            world.setModifierPoll(nil)
            world.update {
                $0.clip = .userCopy
                $0.changeCount += 1
            }
        }
    }

    // MARK: Refused while the quit waits

    /// A refused insertion cancels the session's early clipboard copy, so no copy of the clipboard outlives it.
    @Test func auditARefusalDropsTheSessionsSnapshot() async {
        let world = World()
        let writer = inserter(world)
        writer.queue.refusesInsertions = true
        let early = PendingSnapshot()
        let result = await writer.insert(Self.text, into: fakeTarget(.web), snapshot: early)
        #expect(result.outcome == .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(early.isCancelled)
    }

    /// Undo's borrowed paste refused during the quit: nothing goes on the clipboard and nothing is pending.
    @Test func auditARefusedUndoLeavesTheClipboard() async {
        let world = World()
        let writer = inserter(world)
        writer.queue.refusesInsertions = true
        let result = await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(!result.clipboardNotRestored)
        #expect(world.snapshot.clip == .user && world.snapshot.events.isEmpty)
        #expect(writer.settlePendingRestore() == nil)
    }

    /// A dictation that arrives while the quit waits gets its turn only after the job ahead leaves, is refused then,
    /// and the quit's wait ends only after it left, with nothing pending for the exit.
    @Test func auditADictationBehindTheQuitIsRefusedAtItsTurn() async {
        let world = World()
        let writer = inserter(world)
        let queue = writer.queue
        #expect(queue.tryEnter(.undo))
        queue.refusesInsertions = true
        var order: [String] = []
        let dictation = Task { @MainActor in
            await queue.enter(.dictation)
            let result = await writer.insert(Self.text, into: fakeTarget(.web))
            let refused = result.outcome == .failed(.notInserted(.quitting, appName: "Notes"))
            order.append("dictation \(refused ? "refused" : "wrote")")
            queue.leave()
        }
        #expect(await eventually { queue.queued == 1 })
        let quit = Task { @MainActor in
            let free = await queue.waitUntilFree(limit: .seconds(30))
            order.append("quit free=\(free)")
        }
        for _ in 0..<20 { await Task.yield() }
        queue.leave()
        await dictation.value
        await quit.value
        #expect(order == ["dictation refused", "quit free=true"])
        #expect(world.snapshot.clip == .user && world.snapshot.events.isEmpty)
        #expect(writer.settlePendingRestore() == nil)
    }

    /// An insertion already past its refusal check when the quit starts (in its modifier wait) goes on and puts the
    /// clipboard back itself; the quit waits for it.
    @Test func auditAnInsertionThatBeganFinishesItsRestore() async {
        let world = World()
        let writer = inserter(world)
        world.update { $0.heldPolls = 2 }
        world.setModifierPoll { [writer, world] in
            world.setModifierPoll(nil)
            Task { @MainActor in writer.queue.refusesInsertions = true }
        }
        let result = await writer.insert(Self.text, into: fakeTarget(.web))
        #expect(writer.queue.refusesInsertions, "the quit started during the insertion")
        #expect(result.outcome == .inserted(.verified))
        #expect(result.restore == .restored)
        #expect(world.snapshot.clip == .restored)
        #expect(writer.settlePendingRestore() == nil)
    }

    // MARK: Copy again, bounded

    /// A clipboard that changes during every copy: Halo copies at most twice more, then writes, and the restore puts
    /// back the newest copy it has (the third start's).
    @Test func auditAClipboardThatKeepsChangingIsCopiedTwiceMoreAtMost() async {
        let world = World()
        copyDuringTheModifierWait(world)
        let snapshotter = BusySnapshotter(world: world, from: 2)
        let pasteboard = AuditQuitAttackTests.RecordingPasteboard(world: world)
        let third = world.snapshot.changeCount + 2
        let result = await inserter(world, pasteboard: pasteboard, snapshotter: snapshotter).insert(
            Self.text, into: fakeTarget(.web))
        #expect(snapshotter.starts.withLock { $0 } == 3)
        #expect(result.outcome == .inserted(.verified))
        #expect(pasteboard.restored == [third], "restored the copy of changeCount \(pasteboard.restored)")
    }

    /// Undo's borrow whose second copy-again cannot be taken writes nothing and leaves the person's copy.
    @Test func auditASecondCopyAgainTooLargeStopsABorrow() async {
        let world = World()
        copyDuringTheModifierWait(world)
        let snapshotter = BusySnapshotter(world: world, from: 2, tooLargeAt: 3)
        let writer = inserter(world, snapshotter: snapshotter)
        let result = await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(snapshotter.starts.withLock { $0 } == 3)
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedLarge)
        #expect(world.snapshot.clip == .userCopy)
        #expect(world.snapshot.chordAt == nil)
        #expect(writer.settlePendingRestore() == nil)
    }
}
