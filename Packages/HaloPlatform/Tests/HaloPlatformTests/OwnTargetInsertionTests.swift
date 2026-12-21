import AppKit
import Foundation
import HaloPlatform
import Testing

/// A text view of Halo's own that records what dictation gave it.
@MainActor
final class FakeOwnTarget: OwnTextTarget {
    private(set) var inserted: [String] = []
    var landing = OwnTextLanding.inserted

    func insert(_ text: String) -> OwnTextLanding {
        inserted.append(text)
        return landing
    }
}

/// The in-process route into Halo's own text views (add-notes-editor design.md D8): consulted before the control
/// scope, the target read, the planner and any pasteboard write; with no own target the existing path is unchanged.
@MainActor
struct OwnTargetInsertionTests {
    private let world = World()
    /// Halo's process in these tests; a target with this pid is in Halo's own window.
    private static let haloPID: pid_t = 900

    private func inserter(own: FakeOwnTarget?, scopeReads: @escaping @MainActor () -> Void = {}) -> TextInserter {
        let inserter = TextInserter(
            accessibility: world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock,
            scope: {
                scopeReads()
                return .chosenAppsOnly
            },
            trusted: { _ in false }, pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0),
            ownWindow: OwnWindowText(pid: Self.haloPID) { nil })
        if let own { inserter.ownTarget = { own } }
        return inserter
    }

    @Test func anOwnTargetTakesTheTextInProcess() async {
        let own = FakeOwnTarget()
        var reads = 0
        var landed: [DictationOutcome] = []
        let result = await inserter(own: own) { reads += 1 }
            .insert("hello there", into: fakeTarget(.native, pid: Self.haloPID), onLanded: { landed.append($0) })
        #expect(own.inserted == ["hello there"])
        #expect(result.route == .inProcess)
        #expect(result.route.code == "inProcess")
        #expect(result.outcome == .inserted(.verified))
        #expect(landed == [.inserted(.verified)])
        #expect(reads == 0)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.changeCount == 10)
        #expect(world.snapshot.axWrites == 0)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.value.value == "Hi ")
    }

    /// Words the view queues (busy, or an input method composing) settle as inserted but unverified, never as
    /// verified before they are in the note (add-notes-live-editing D4).
    @Test func aQueuedInsertIsUnverified() async {
        let own = FakeOwnTarget()
        own.landing = .pending
        var landed: [DictationOutcome] = []
        let result = await inserter(own: own)
            .insert("hello", into: fakeTarget(.native, pid: Self.haloPID), onLanded: { landed.append($0) })
        #expect(own.inserted == ["hello"])
        #expect(result.outcome == .inserted(.unverified))
        #expect(result.verify == .unverified)
        #expect(result.verifiedAt == nil)
        #expect(landed == [.inserted(.unverified)])
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func aCancelledSessionNeverReachesTheOwnTarget() async {
        let own = FakeOwnTarget()
        let result = await inserter(own: own).insert(
            "hello", into: fakeTarget(.native, pid: Self.haloPID), proceed: { false })
        #expect(own.inserted.isEmpty)
        #expect(result.outcome == .cancelled)
    }

    /// Words captured for another app's field keep that target when a note took the focus meanwhile (M27).
    @Test func anotherAppsTargetNeverGoesToAFocusedNote() async {
        let own = FakeOwnTarget()
        var reads = 0
        let result = await inserter(own: own) { reads += 1 }.insert("hello", into: fakeTarget(.native))
        #expect(own.inserted.isEmpty)
        #expect(reads == 1)
        #expect(result.route == .clipboardOnly(.appNotAllowed))
        #expect(world.snapshot.clip == .plain("hello"))
    }

    @Test func withNoOwnTargetTheExistingPathRuns() async {
        var reads = 0
        let result = await inserter(own: nil) { reads += 1 }.insert("hello", into: fakeTarget(.native))
        // Chosen apps only and the app is not trusted: the words are copied, as before.
        #expect(reads == 1)
        #expect(result.route == .clipboardOnly(.appNotAllowed))
        #expect(world.snapshot.clip == .plain("hello"))
    }

    // MARK: Through the controller

    @Test func aSessionIntoAFocusedNoteSkipsTheTargetReadAndTheScope() async {
        let rig = DictationRig()
        let own = FakeOwnTarget()
        rig.inserter.ownTarget = { own }
        rig.controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.controller.target != nil })
        let targetReads = rig.ax.targetReads
        let scopeReads = rig.scopeReads
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(own.inserted == ["hello there"])
        #expect(rig.ax.targetReads == targetReads)
        #expect(rig.scopeReads == scopeReads)
        #expect(rig.world.snapshot.clip == .user)
        #expect(rig.world.snapshot.axWrites == 0)
        #expect(rig.world.snapshot.events.isEmpty)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// Words a busy or composing note queues settle unverified in process, which the store edition's
    /// paste notice skips: no clipboard was written. A session that pastes elsewhere is not in process.
    @Test func queuedWordsSayTheyWentInProcess() async {
        let rig = DictationRig()
        rig.controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(!rig.controller.lastOutcomeInProcess)

        let own = FakeOwnTarget()
        own.landing = .pending
        rig.inserter.ownTarget = { own }
        rig.fnDown()
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { own.inserted == ["hello there"] })
        #expect(await eventually { rig.controller.lastOutcome == .inserted(.unverified) })
        #expect(rig.controller.lastOutcomeInProcess)
        let changeCount = rig.world.snapshot.changeCount
        rig.controller.pasteLast()
        #expect(await eventually { own.inserted.count == 2 })
        #expect(rig.world.snapshot.changeCount == changeCount)
    }

    @Test func pasteLastIntoAFocusedNoteGoesInProcess() async {
        let rig = DictationRig()
        rig.controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        let own = FakeOwnTarget()
        rig.inserter.ownTarget = { own }
        let targetReads = rig.ax.targetReads
        let scopeReads = rig.scopeReads
        let changeCount = rig.world.snapshot.changeCount
        rig.controller.pasteLast()
        #expect(await eventually { own.inserted == ["hello there"] })
        #expect(rig.ax.targetReads == targetReads)
        #expect(rig.scopeReads == scopeReads)
        #expect(rig.world.snapshot.changeCount == changeCount)
    }

    /// A hands-free session started in another app's text field never lands in a note that has the focus at the end
    /// (D7's focus-change rule, M27): the words are kept for Paste Last, as `develop` does for any other target.
    @Test func aHandsFreeSessionFromAnotherAppIsNotInsertedIntoANote() async {
        let rig = DictationRig()
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.controller.target?.app == DictationRig.notes })
        let own = FakeOwnTarget()
        rig.frontmost = DictationRig.halo
        rig.inserter.ownTarget = { own }
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.focusChanged, appName: "Notes")) })
        #expect(own.inserted.isEmpty)
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.controller.lastTranscript?.text == "hello there")
    }

    /// The note's Dictate item starts a locked session in the note itself (D18): its words go there.
    @Test func aHandsFreeSessionStartedInTheNoteGoesThere() async {
        let rig = DictationRig()
        let own = FakeOwnTarget()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = NSTextView()
        rig.inserter.ownTarget = { own }
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.controller.target?.app == DictationRig.halo })
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        #expect(own.inserted == ["hello there"])
    }

    /// A push-to-talk session released in another app keeps that app as its target when a note takes the focus
    /// while cleanup runs and the app stays frontmost (M27).
    @Test func focusMovingIntoANoteDuringCleanupKeepsTheReleasedTarget() async throws {
        let rig = DictationRig()
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        defer { rig.cleanup.releaseHung() }
        rig.controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        try #require(await eventually { rig.cleanup.hungCount == 1 })
        let own = FakeOwnTarget()
        rig.inserter.ownTarget = { own }
        rig.cleanup.releaseHung()
        #expect(await eventually { rig.controller.lastOutcome != nil })
        #expect(own.inserted.isEmpty)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }
}
