import Carbon.HIToolbox
import CoreGraphics
import HaloPlatform
import Testing

/// The stuck-key guarantee (add-dictation D3, D4, K18; hotkeys spec "Stuck keys cannot hold a
/// session"). The 250 ms poll and the controller's reconcile on a mapper request are tested
/// with the controller (task 8.4).
@MainActor
struct StuckKeyTests {
    private static let fn = CGKeyCode(kVK_Function)

    /// (a) A dropped key-up is reconciled at the next event.
    @Test func droppedKeyUpIsReconciledAtTheNextEvent() {
        var mapper = KeyMapper()
        var machine = DictationMachine()
        if case .input(let input) = mapper.map(.flags(keyCode: Self.fn, flags: .maskSecondaryFn, machTime: 1)) {
            _ = machine.handle(input, at: .zero)
        }
        #expect(machine.snapshot.active?.mode == .pushToTalk)
        // The Fn key-up never arrives; the next event is a Shift press, before which
        // `flagsState` reports nothing held.
        let inputs = mapper.reconcile(flags: [], at: 2)
        #expect(inputs == [.keyUp(at: 2)])
        for input in inputs { _ = machine.handle(input, at: .seconds(2)) }
        #expect(mapper.map(.flags(keyCode: CGKeyCode(kVK_Shift), flags: .maskShift, machTime: 2)) == .none)
        #expect(!mapper.isHeld)
        #expect(machine.snapshot.active == nil)
        #expect(machine.snapshot.finalizing == [1])
        #expect(SessionKeys.desired(for: machine.snapshot, keySpace: true, key: .fn, chordHeld: false) == [.escape])
    }

    /// (b) A disabled tap becomes a reconcile request.
    @Test func tapDisabledRequestsAReconcile() {
        var mapper = KeyMapper()
        _ = mapper.map(.flags(keyCode: Self.fn, flags: .maskSecondaryFn, machTime: 1))
        #expect(mapper.map(.tapDisabled(.timeout)) == .reconcile)
        #expect(mapper.map(.tapDisabled(.userInput)) == .reconcile)
        #expect(mapper.reconcile(flags: [], at: 3) == [.keyUp(at: 3)])
    }

    /// (c) Random events with dropped key-ups, for each key and the chord.
    @Test(arguments: HoldVariant.allCases)
    func randomizedSequencesNeverStickSpace(variant: HoldVariant) {
        var spaceWithoutBelief = 0
        var spaceWithoutPhysicalFn = 0
        var spaceDesired = 0
        let world = KeyWorld(
            variant: variant, dropKeyUps: true,
            check: { world in
                if world.desired.contains(.space) { spaceDesired += 1 }
                if world.desired.contains(.space) && !(variant.key == .fn && world.mapper.keyHeld) {
                    spaceWithoutBelief += 1
                }
            },
            checkAfterReconcile: { world, flags in
                if world.desired.contains(.space) && !flags.contains(.maskSecondaryFn) {
                    spaceWithoutPhysicalFn += 1
                }
            })
        world.run(steps: 10_000)
        #expect(spaceWithoutBelief == 0)
        #expect(spaceWithoutPhysicalFn == 0)
        #expect((spaceDesired > 0) == (variant.key == .fn), "the sequence held Fn in push-to-talk sessions")

        world.releaseAllAndReconcile()
        let snapshot = world.machine.snapshot
        #expect(!world.mapper.isHeld)
        #expect(!snapshot.keyHeld)
        #expect(snapshot.active?.mode != .pushToTalk, "no push-to-talk session outlives the reconcile")
        #expect(!world.desired.contains(.space))
        // What remains desired belongs to a locked or finalizing session, which only the user ends.
        world.endSessions()
        #expect(world.desired.isEmpty)
    }

    /// (d) Idle, inserted and failed states desire nothing, whatever is held.
    @Test func noSessionDesiresNothing() {
        var machine = DictationMachine()
        _ = machine.handle(.keyDown(at: 0, chord: false), at: .zero)
        _ = machine.handle(.keyUp(at: 1), at: .seconds(1))
        _ = machine.handle(.keyDown(at: 2, chord: false), at: .seconds(2))
        _ = machine.handle(.keyUp(at: 3), at: .seconds(3))
        _ = machine.handle(.settled(1, .inserted(.verified)), at: .seconds(4))
        _ = machine.handle(.settled(2, .failed(.copiedInstead(.typingOff, appName: nil))), at: .seconds(5))
        // Fn held again, then discarded by an arrow key: idle with the key still down.
        _ = machine.handle(.keyDown(at: 4, chord: false), at: .seconds(6))
        _ = machine.handle(.otherKey(at: 5), at: .seconds(6) + .milliseconds(50))
        let snapshots = [MachineSnapshot(), MachineSnapshot(keyHeld: true), machine.snapshot]
        #expect(machine.snapshot.isIdle && machine.snapshot.keyHeld)
        for snapshot in snapshots {
            for key in DictationKey.allCases {
                for keySpace in [true, false] {
                    for chordHeld in [true, false] {
                        #expect(
                            SessionKeys.desired(for: snapshot, keySpace: keySpace, key: key, chordHeld: chordHeld)
                                .isEmpty)
                    }
                }
            }
        }
    }

    @Test func spaceOnlyForFnWithFnSpaceOn() {
        let holding = MachineSnapshot(active: ActiveSession(id: 1, mode: .pushToTalk), keyHeld: true)
        #expect(SessionKeys.desired(for: holding, keySpace: true, key: .fn, chordHeld: false) == [.escape, .space])
        #expect(SessionKeys.desired(for: holding, keySpace: false, key: .fn, chordHeld: false) == [.escape])
        #expect(SessionKeys.desired(for: holding, keySpace: true, key: .rightCommand, chordHeld: false) == [.escape])
        #expect(SessionKeys.desired(for: holding, keySpace: true, key: .fn, chordHeld: true) == [.escape])
        let locked = MachineSnapshot(active: ActiveSession(id: 1, mode: .handsFree), keyHeld: true)
        #expect(SessionKeys.desired(for: locked, keySpace: true, key: .fn, chordHeld: false) == [.escape, .pause])
    }
}
