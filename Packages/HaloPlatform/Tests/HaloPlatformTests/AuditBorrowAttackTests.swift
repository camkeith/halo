import AppKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// Round 2 run-audit attacks on Undo's borrowed clipboard and the insertion queue (add-voice-commands slice 2), adapted
/// to the round 2 decision: cancellation stops an insertion only before its chord, and every writer is a job on one
/// `InsertionQueue`.
@MainActor
struct AuditBorrowAttackTests {
    static let original = "hey jon"
    static let transcript = "see you friday"

    /// Like `SystemInsertionClock`: in a cancelled task `Task.sleep` throws and `try?` drops it, so the sleep returns
    /// at once. The world's time moves 1 ms for it (the AX read that follows).
    final class LiveLikeClock: InsertionClock {
        let base: FakeClock
        init(_ base: FakeClock) { self.base = base }
        var now: Duration { base.now }
        func sleep(for duration: Duration) async {
            if Task.isCancelled {
                await base.sleep(for: .milliseconds(1))
                return
            }
            await base.sleep(for: duration)
        }
    }

    /// `LiveLikeClock` that cancels the inserting task at its first sleep after the chord, as a lock or a new command
    /// would while the paste is in flight.
    final class CancelAfterChordClock: InsertionClock {
        let base: FakeClock
        let world: World
        let cancel = Mutex<(@Sendable () -> Void)?>(nil)
        init(_ base: FakeClock, world: World) {
            self.base = base
            self.world = world
        }
        var now: Duration { base.now }
        func sleep(for duration: Duration) async {
            if world.snapshot.chordAt != nil,
                let cancel = cancel.withLock({ value -> (@Sendable () -> Void)? in
                    defer { value = nil }
                    return value
                })
            {
                cancel()
            }
            if Task.isCancelled {
                await base.sleep(for: .milliseconds(1))
                return
            }
            await base.sleep(for: duration)
        }
    }

    /// One clipboard shared by two inserters: a snapshot holds what is on it now, and a restore puts exactly that back.
    @MainActor final class SharedClipboard: PasteboardWriting, ClipboardSnapshotting {
        nonisolated(unsafe) var clip = Clip.user
        nonisolated(unsafe) var count = 10
        var accessBehavior: PasteboardAccess = .default
        var changeCount: Int { count }
        var promiseServed: Bool { false }
        /// The world whose target pastes what is on this clipboard.
        let world: World

        init(world: World) { self.world = world }

        private func put(_ new: Clip) -> Int {
            clip = new
            count += 1
            world.update {
                $0.clip = new
                $0.changeCount += 1
            }
            return count
        }

        func writePromise(_ text: String) -> PasteboardWriteResult { .written(changeCount: put(.promise(text))) }
        func writePlain(_ text: String, markers: Bool, dictated: Bool) -> PasteboardWriteResult {
            .written(changeCount: put(.plain(text)))
        }
        func restore(_ snapshot: ClipboardSnapshot) -> Bool {
            let raw = String(decoding: snapshot.items.first?.first?.data ?? Data(), as: UTF8.self)
            if raw.hasPrefix("promise:") {
                _ = put(.promise(String(raw.dropFirst("promise:".count))))
            } else {
                _ = put(.user)
            }
            return true
        }

        nonisolated func start() -> PendingSnapshot {
            let pending = PendingSnapshot()
            let raw: String
            if case .promise(let text) = clip { raw = "promise:" + text } else { raw = "user" }
            pending.finish(
                ClipboardSnapshot(
                    changeCount: count, items: [[.init(type: "public.utf8-plain-text", data: Data(raw.utf8))]]))
            return pending
        }
    }

    private func inserter(
        _ world: World, clock: any InsertionClock, pasteboard: (any PasteboardWriting)? = nil,
        snapshotter: (any ClipboardSnapshotting)? = nil, major: Int = 26
    ) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: pasteboard ?? FakePasteboard(world: world),
            snapshotter: snapshotter ?? FakeSnapshotter(world: world), poster: world.makePoster(), clock: clock,
            scope: { .full }, trusted: { _ in true }, pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: 1, patchVersion: 0))
    }

    /// A cancel that arrives after the chord (lock, a new command) must not cut the waits: the live clock's sleeps
    /// would return at once, so a slow app would be given back the earlier clipboard long before the 1 s the borrow
    /// promises, and could paste it where Halo's text was selected (the 151 ms collapse). Adapted: the cancel comes
    /// once the chord is out, because a cancel before it now stops the insertion (next test).
    @Test func auditACancelledBorrowedPasteStillWaitsBeforeGivingTheClipboardBack() async throws {
        let world = World()
        world.update { $0.keyLanding = .late(.milliseconds(500)) }
        let clock = CancelAfterChordClock(world.clock, world: world)
        let writer = inserter(world, clock: clock)
        let undo = Task { await writer.insert(Self.original, into: fakeTarget(.web), returnsClipboard: true) }
        clock.cancel.withLock { $0 = { undo.cancel() } }
        let result = await undo.value
        #expect(undo.isCancelled)
        let chord = try #require(world.snapshot.chordAt, "the chord was not posted")
        let restored = try #require(world.snapshot.restoredAt)
        #expect(
            restored - chord >= TextInserter.unverifiedRestoreDelay,
            "restored \(restored - chord) after the chord, the app takes the paste at 500 ms")
        #expect(result.outcome == .inserted(.verified))
    }

    /// A cancel before the chord stops the insertion: nothing is pasted and the clipboard is untouched.
    @Test func auditACancelledUndoInsertSendsNoChord() async {
        let world = World()
        let writer = inserter(world, clock: LiveLikeClock(world.clock))
        let undo = Task { await writer.insert(Self.original, into: fakeTarget(.web), returnsClipboard: true) }
        undo.cancel()
        let result = await undo.value
        #expect(world.snapshot.events.isEmpty, "a cancelled Undo still pasted")
        #expect(world.snapshot.clip == .user)
        #expect(result.outcome == .cancelled)
    }

    /// Paste Last during Undo's borrow. Adapted: both are jobs on one queue, as `DictationController.pasteLast` and the
    /// App's Undo are, so Paste Last starts after Undo's restore and its snapshot holds the person's clipboard, never
    /// the original.
    @Test func auditPasteLastDuringABorrowedUndoLeavesTheOriginalOnTheClipboard() async throws {
        let undoWorld = World()
        undoWorld.update { $0.keyLanding = .ignores }
        let pasteWorld = World()
        let clipboard = SharedClipboard(world: pasteWorld)
        let undoClock = ManualClock()
        let undoWriter = inserter(undoWorld, clock: undoClock, pasteboard: clipboard, snapshotter: clipboard)
        let pasteWriter = inserter(pasteWorld, clock: pasteWorld.clock, pasteboard: clipboard, snapshotter: clipboard)
        let queue = InsertionQueue()

        let undo = Task {
            await queue.enter(.undo)
            defer { queue.leave() }
            return await undoWriter.insert(Self.original, into: fakeTarget(.web), returnsClipboard: true)
        }
        // Undo's chord is out and it waits for the read-back.
        for _ in 0..<2000 where !(undoWorld.snapshot.chordAt != nil && undoClock.sleepers > 0) {
            try? await Task.sleep(for: .milliseconds(1))
        }
        try #require(undoWorld.snapshot.chordAt != nil)
        #expect(clipboard.clip == .promise(Self.original))

        // Paste Last now: it waits for its turn.
        let paste = Task {
            await queue.enter(.pasteLast)
            defer { queue.leave() }
            let clipAtStart = clipboard.clip
            let result = await pasteWriter.insert(Self.transcript, into: fakeTarget(.web))
            return (clipAtStart, result)
        }
        for _ in 0..<200 where queue.queued == 0 { await Task.yield() }
        #expect(queue.queued == 1)

        // Undo's read-back and its one-second look run out.
        let done = Mutex(false)
        let waiter = Task {
            let r = await undo.value
            done.withLock { $0 = true }
            return r
        }
        for _ in 0..<3000 where !done.withLock({ $0 }) {
            undoClock.advance(by: .milliseconds(10))
            try? await Task.sleep(for: .milliseconds(1))
        }
        let undone = await waiter.value
        #expect(undone.outcome == .cancelled)
        let (clipAtStart, pasted) = await paste.value
        #expect(clipAtStart == .user, "Paste Last started while the original was on the clipboard")
        #expect(pasted.outcome == .inserted(.verified))
        #expect(clipboard.clip == .user, "the original stayed on the clipboard: \(undone.restore)")
    }

    /// The clipboard privacy setting changes between Undo's paste and its restore: the borrowed original is cleared
    /// from the clipboard, and the result says the clipboard was not put back.
    @Test func auditAPolicyChangeMidUndoLeavesTheOriginalUntold() async throws {
        let world = World()
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        world.update {
            $0.readable = false  // unverified: the restore waits a second
        }
        let clock = ManualClock()
        let writer = inserter(world, clock: clock, pasteboard: pasteboard, major: 27)
        let undo = Task { await writer.insert(Self.original, into: fakeTarget(.web), returnsClipboard: true) }
        for _ in 0..<2000 where !(world.snapshot.chordAt != nil && clock.sleepers > 0) {
            try? await Task.sleep(for: .milliseconds(1))
        }
        try #require(world.snapshot.chordAt != nil)
        pasteboard.accessBehavior = .ask
        let done = Mutex(false)
        let waiter = Task {
            let r = await undo.value
            done.withLock { $0 = true }
            return r
        }
        for _ in 0..<3000 where !done.withLock({ $0 }) {
            clock.advance(by: .milliseconds(10))
            try? await Task.sleep(for: .milliseconds(1))
        }
        let result = await waiter.value
        #expect(world.snapshot.clip != .promise(Self.original), "outcome \(result.outcome) restore \(result.restore)")
        #expect(world.snapshot.clip == .cleared)
        #expect(result.restore == .skippedPolicy && result.clipboardNotRestored)
    }

    // MARK: InsertionQueue (the gate's attacks, for the queue that replaced it)

    @Test func auditLeaveWithoutEnterAndRepeatedEntersStayConsistent() async {
        let queue = InsertionQueue()
        queue.leave()
        queue.leave()
        #expect(!queue.isBusy)
        #expect(queue.tryEnter(.dictation))
        #expect(!queue.tryEnter(.dictation))
        queue.leave()
        #expect(!queue.isBusy)
        // Two waiters go one at a time, in order.
        #expect(queue.tryEnter(.dictation))
        var order: [String] = []
        let a = Task { @MainActor in
            await queue.enter(.dictation)
            order.append("a")
        }
        for _ in 0..<200 where queue.queued < 1 { await Task.yield() }
        let b = Task { @MainActor in
            await queue.enter(.dictation)
            order.append("b")
        }
        for _ in 0..<200 where queue.queued < 2 { await Task.yield() }
        #expect(queue.queued == 2)
        queue.leave()
        await a.value
        #expect(order == ["a"] && queue.isBusy)
        queue.leave()
        await b.value
        #expect(order == ["a", "b"] && queue.isBusy)
        queue.leave()
        #expect(!queue.isBusy && queue.queued == 0)
        #expect(queue.waits == 2)
    }
}
