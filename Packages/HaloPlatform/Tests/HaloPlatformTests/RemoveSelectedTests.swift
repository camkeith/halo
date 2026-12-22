import Carbon.HIToolbox
import CoreGraphics
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// `TextInserter.removeSelected` (add-voice-commands slice 3): Undo of a draft presses Delete once on the text that
/// Halo inserted and has just selected again, and never uses the clipboard.
@MainActor struct RemoveSelectedTests {
    static let draft = "Friday works for me."
    private let world = World()

    /// The field as `CommandSelection.reselect` leaves it: the draft in the middle, selected.
    private init() {
        world.update { state in
            state.value = TextState(value: "Hi " + Self.draft + " Jon", caret: 3 + Self.draft.utf16.count)
            state.selected = Self.draft.utf16.count
        }
    }

    private func inserter(
        scope: ControlScope = .full, trusted: Bool = true, clock: (any InsertionClock)? = nil,
        gate: (@MainActor (pid_t) -> Bool)? = nil
    ) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: clock ?? world.clock, scope: { scope }, trusted: { _ in trusted },
            pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0), pasteGate: gate)
    }

    private var untouched: Bool {
        world.snapshot.clip == .user && world.snapshot.changeCount == 10 && world.snapshot.restores == 0
    }

    @Test(arguments: [AppClass.native, .web, .chromium, .other]) func oneDeleteTakesTheDraftOut(app: AppClass) async {
        let result = await inserter().removeSelected(Self.draft, from: fakeTarget(app))
        #expect(result.outcome == .inserted(.verified) && result.verify == .verified)
        #expect(world.snapshot.value == TextState(value: "Hi  Jon", caret: 3))
        let keys = world.snapshot.events
        #expect(keys.map(\.keyCode) == [Int64(kVK_Delete), Int64(kVK_Delete)] && keys.map(\.down) == [true, false])
        #expect(keys.allSatisfy { $0.flags == 0 && $0.marker == TapFilter.marker && $0.pid == 4242 })
        // Neither the AX write nor the clipboard.
        #expect(world.snapshot.axWrites == 0 && untouched && result.restore == .none)
    }

    /// The selection must end with the draft: anything else would be deleted instead.
    @Test func nothingIsSentWhenTheFieldHoldsOtherText() async {
        for value in [TextState(value: "Hi Friday works for you. Jon", caret: 24), TextState(value: "", caret: 0)] {
            world.update { $0.value = value }
            let result = await inserter().removeSelected(Self.draft, from: fakeTarget(.native))
            #expect(result.outcome == .cancelled && world.snapshot.events.isEmpty)
        }
        world.update { $0.value = TextState(value: "Hi " + Self.draft, caret: nil) }
        #expect(await inserter().removeSelected(Self.draft, from: fakeTarget(.native)).outcome == .cancelled)
        world.update { $0.readable = false }
        #expect(await inserter().removeSelected(Self.draft, from: fakeTarget(.native)).outcome == .cancelled)
        #expect(await inserter().removeSelected("", from: fakeTarget(.native)).outcome == .cancelled)
        #expect(world.snapshot.events.isEmpty)
    }

    /// The person clicked behind the draft before the key: nothing is selected any more, and Delete would take one
    /// character of the draft. Part of it selected is not the draft either.
    @Test(arguments: [0, 5]) func nothingIsSentWhenTheSelectionIsGone(selected: Int) async {
        world.update { $0.selected = selected }
        let result = await inserter().removeSelected(Self.draft, from: fakeTarget(.native))
        #expect(result.outcome == .cancelled && world.snapshot.events.isEmpty)
        #expect(world.snapshot.value.value == "Hi " + Self.draft + " Jon")
    }

    @Test func nothingIsSentWhereHaloMayNotType() async {
        #expect(
            await inserter(scope: .notGranted).removeSelected(Self.draft, from: fakeTarget(.native)).outcome
                == .cancelled)
        let untrusted = inserter(scope: .chosenAppsOnly, trusted: false)
        #expect(await untrusted.removeSelected(Self.draft, from: fakeTarget(.native)).outcome == .cancelled)
        #expect(
            await inserter().removeSelected(Self.draft, from: fakeTarget(.native, secure: true)).outcome == .cancelled)
        #expect(
            await inserter(gate: { _ in true }).removeSelected(Self.draft, from: fakeTarget(.native)).outcome
                == .cancelled)
        #expect(world.snapshot.events.isEmpty && untouched)
    }

    @Test func aQuitRefusesItAndARetirementStopsItBeforeTheKey() async {
        let quitting = inserter()
        quitting.queue.refusesInsertions = true
        #expect(
            await quitting.removeSelected(Self.draft, from: fakeTarget(.native)).outcome
                == .failed(.notInserted(.quitting, appName: "Notes")))
        let polls = Mutex(0)
        // Retired while a modifier is still held, right before the key.
        world.update { $0.heldPolls = 3 }
        world.setModifierPoll { polls.withLock { $0 += 1 } }
        let result = await inserter().removeSelected(Self.draft, from: fakeTarget(.native)) {
            polls.withLock { $0 } < 2
        }
        #expect(result.outcome == .cancelled && world.snapshot.events.isEmpty)
    }

    @Test func aSlowAppIsLookedAtOnceMore() async {
        world.update { $0.keyLanding = .late(.milliseconds(700)) }
        let result = await inserter().removeSelected(Self.draft, from: fakeTarget(.web))
        #expect(result.outcome == .inserted(.verified) && world.snapshot.value.value == "Hi  Jon")
        #expect(world.clock.now >= TextInserter.unverifiedRestoreDelay)
    }

    @Test func anAppThatIgnoresTheKeyIsNotCalledUndone() async {
        world.update { $0.keyLanding = .ignores }
        let result = await inserter().removeSelected(Self.draft, from: fakeTarget(.web))
        #expect(result.outcome == .cancelled && result.verify == .failed)
    }

    @Test func anotherChangeIsNotCalledVerified() async {
        world.update { $0.keyLanding = .wrong }
        let result = await inserter().removeSelected(Self.draft, from: fakeTarget(.web))
        #expect(result.outcome == .inserted(.unverified) && result.verify == .unverified)
    }

    @Test func theTextIsCutOutByUTF16Units() {
        #expect(TextInserter.without("🚀", in: TextState(value: "a🚀b", caret: 3)) == "ab")
        #expect(TextInserter.without("🚀", in: TextState(value: "a🚀b", caret: 4)) == nil)
        #expect(TextInserter.without("🚀", in: TextState(value: "a🚀b", caret: nil)) == nil)
    }
}
