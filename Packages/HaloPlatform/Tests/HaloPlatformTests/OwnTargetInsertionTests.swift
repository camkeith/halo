import Foundation
import HaloPlatform
import Testing

/// A text view of Halo's own that records what dictation gave it.
@MainActor
final class FakeOwnTarget: OwnTextTarget {
    private(set) var inserted: [String] = []

    func insert(_ text: String) { inserted.append(text) }
}

/// The in-process route into Halo's own text views (add-notes-editor design.md D8): consulted before the control
/// scope, the target read, the planner and any pasteboard write; with no own target the existing path is unchanged.
@MainActor
struct OwnTargetInsertionTests {
    private let world = World()

    private func inserter(own: FakeOwnTarget?, scopeReads: @escaping @MainActor () -> Void = {}) -> TextInserter {
        let inserter = TextInserter(
            accessibility: world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock,
            scope: {
                scopeReads()
                return .chosenAppsOnly
            },
            trusted: { _ in false }, pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
        if let own { inserter.ownTarget = { own } }
        return inserter
    }

    @Test func anOwnTargetTakesTheTextInProcess() async {
        let own = FakeOwnTarget()
        var reads = 0
        var landed: [DictationOutcome] = []
        let result = await inserter(own: own) { reads += 1 }
            .insert("hello there", into: fakeTarget(.native), onLanded: { landed.append($0) })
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

    @Test func aCancelledSessionNeverReachesTheOwnTarget() async {
        let own = FakeOwnTarget()
        let result = await inserter(own: own).insert("hello", into: fakeTarget(.native), proceed: { false })
        #expect(own.inserted.isEmpty)
        #expect(result.outcome == .cancelled)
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
}
