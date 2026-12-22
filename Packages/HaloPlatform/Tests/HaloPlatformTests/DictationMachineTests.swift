import HaloPlatform
import Testing

/// One test per D5 row, plus the edge cases of task 4.1. Times are fixed instants; no clock.
struct DictationMachineTests {
    private static let down = MachineInput.keyDown(at: 0, chord: false)
    private static let chordDown = MachineInput.keyDown(at: 0, chord: true)
    private static let up = MachineInput.keyUp(at: 0)
    private static let other = MachineInput.otherKey(at: 0)
    private static let cap = Duration.seconds(60 * 60)

    private func ms(_ value: Int) -> Duration { .milliseconds(value) }
    private func minutes(_ value: Int) -> Duration { .seconds(value * 60) }

    private func started(_ id: SessionNumber, _ mode: DictationMode) -> [MachineEffect] {
        [.startCapture, .prewarm, .beginSession(id, mode), .signal(.keyDown(id)), .scheduleCap(after: Self.cap)]
    }

    private func mode(_ machine: DictationMachine) -> DictationMode? { machine.snapshot.active?.mode }

    /// A hands-free session 1 started by a double-tap at 0 and 300 ms; returns at 400 ms.
    private func handsFree(_ machine: inout DictationMachine) {
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(100))
        _ = machine.handle(Self.down, at: ms(300))
        _ = machine.handle(Self.up, at: ms(400))
    }

    // MARK: D5 rows

    @Test func keyDownStartsPushToTalk() {
        var machine = DictationMachine()
        #expect(machine.handle(Self.down, at: ms(0)) == started(1, .pushToTalk))
        #expect(machine.snapshot.active == ActiveSession(id: 1, mode: .pushToTalk))
        #expect(machine.snapshot.keyHeld)
    }

    @Test func doubleTapLocksHandsFree() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(Self.up, at: ms(150)) == [.cancelTimers, .cancel(1), .signal(.settled(1, .discarded))])
        #expect(machine.handle(Self.down, at: ms(450)) == started(2, .handsFree))
        #expect(machine.handle(Self.up, at: ms(600)).isEmpty)
        #expect(mode(machine) == .handsFree)
    }

    @Test func doubleTapWindowEdges() {
        var locks = DictationMachine()
        _ = locks.handle(Self.down, at: ms(0))
        _ = locks.handle(Self.up, at: ms(100))
        _ = locks.handle(Self.down, at: ms(599))
        #expect(mode(locks) == .handsFree)

        var late = DictationMachine()
        _ = late.handle(Self.down, at: ms(0))
        _ = late.handle(Self.up, at: ms(100))
        _ = late.handle(Self.down, at: ms(601))
        #expect(mode(late) == .pushToTalk)
    }

    @Test func secureFieldWhileListeningCancels() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(
            machine.handle(.secureFieldDetected(1), at: ms(30)) == [
                .cancelTimers, .cancel(1), .signal(.settled(1, .failed(.notInserted(.secureField, appName: nil)))),
            ])
        #expect(machine.snapshot.isIdle)
        #expect(machine.handle(Self.up, at: ms(2000)).isEmpty)
    }

    @Test func secureFieldWhilePausedCancels() {
        var machine = DictationMachine()
        _ = machine.handle(.toggle, at: ms(0))
        _ = machine.handle(.pause, at: ms(100))
        #expect(
            machine.handle(.secureFieldDetected(1), at: ms(200)) == [
                .cancelTimers, .cancel(1), .signal(.settled(1, .failed(.notInserted(.secureField, appName: nil)))),
            ])
        #expect(machine.snapshot.isIdle)
    }

    @Test func secureFieldForAnEndedSessionIsIgnored() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(100))
        _ = machine.handle(Self.down, at: ms(1000))
        #expect(machine.handle(.secureFieldDetected(1), at: ms(1010)).isEmpty)
        #expect(mode(machine) == .pushToTalk)
    }

    @Test func shortReleaseDiscards() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(Self.up, at: ms(299)) == [.cancelTimers, .cancel(1), .signal(.settled(1, .discarded))])
        #expect(machine.snapshot.isIdle)
    }

    @Test func tapBehaviorStartsToggle() {
        var machine = DictationMachine(configuration: .init(keyBehavior: .tap))
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(Self.up, at: ms(150)).isEmpty)
        #expect(mode(machine) == .toggle)
        #expect(machine.handle(Self.down, at: ms(5000)) == [.cancelTimers, .finish(1, holding: nil)])
        #expect(machine.handle(Self.up, at: ms(5100)).isEmpty)
        #expect(machine.snapshot.finalizing == [1])
        #expect(machine.snapshot.active == nil)
    }

    @Test func tapBehaviorHasNoDoubleTapLock() {
        var machine = DictationMachine(configuration: .init(keyBehavior: .tap))
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(100))
        _ = machine.handle(Self.down, at: ms(300))
        #expect(machine.snapshot.finalizing == [1])
        #expect(machine.snapshot.active == nil)
    }

    @Test func releaseAfterMinimumHoldFinalizes() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(Self.up, at: ms(300)) == [.cancelTimers, .finish(1, holding: nil)])
        #expect(machine.snapshot.finalizing == [1])
    }

    @Test func otherKeyUnderMinimumHoldDiscards() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(
            machine.handle(Self.other, at: ms(100)) == [.cancelTimers, .cancel(1), .signal(.settled(1, .discarded))])
        #expect(machine.handle(Self.up, at: ms(400)).isEmpty)
        #expect(machine.snapshot.isIdle)
    }

    @Test func otherKeyAfterMinimumHoldIsIgnored() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(Self.other, at: ms(300)).isEmpty)
        #expect(mode(machine) == .pushToTalk)
    }

    @Test func otherKeyDuringChordHoldDiscardsAtAnyTime() {
        var machine = DictationMachine()
        _ = machine.handle(Self.chordDown, at: ms(0))
        #expect(machine.snapshot.active?.startedByChord == true)
        #expect(!machine.snapshot.keyHeld)
        #expect(
            machine.handle(Self.other, at: ms(2000)) == [.cancelTimers, .cancel(1), .signal(.settled(1, .discarded))])
    }

    @Test func spaceLocksAndSwallowsTheRestOfThePress() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(.space, at: ms(1000)).isEmpty)
        #expect(mode(machine) == .handsFree)
        #expect(machine.handle(Self.up, at: ms(1200)).isEmpty)
        #expect(machine.handle(.space, at: ms(1300)).isEmpty)
        #expect(mode(machine) == .handsFree)
    }

    @Test func spaceIgnoredWhenOffOrChord() {
        var off = DictationMachine(configuration: .init(fnSpace: false))
        _ = off.handle(Self.down, at: ms(0))
        _ = off.handle(.space, at: ms(500))
        #expect(mode(off) == .pushToTalk)

        var chord = DictationMachine()
        _ = chord.handle(Self.chordDown, at: ms(0))
        _ = chord.handle(.space, at: ms(500))
        #expect(mode(chord) == .pushToTalk)
    }

    @Test func keyDownEndsLockedSessionAndSwallowsThePress() {
        var machine = DictationMachine()
        handsFree(&machine)
        #expect(machine.handle(Self.down, at: ms(5000)) == [.cancelTimers, .finish(2, holding: nil)])
        #expect(machine.handle(Self.up, at: ms(5100)).isEmpty)
        #expect(machine.snapshot.active == nil)
        #expect(machine.snapshot.finalizing == [2])
    }

    @Test func toggleEndsLockedSession() {
        var machine = DictationMachine()
        handsFree(&machine)
        #expect(machine.handle(.toggle, at: ms(5000)) == [.cancelTimers, .finish(2, holding: nil)])
    }

    @Test func toggleStartsAtIdle() {
        var machine = DictationMachine()
        #expect(machine.handle(.toggle, at: ms(0)) == started(1, .toggle))
        #expect(machine.handle(.toggle, at: ms(3000)) == [.cancelTimers, .finish(1, holding: nil)])
    }

    @Test func toggleDuringPushToTalkIsIgnored() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(.toggle, at: ms(500)).isEmpty)
        #expect(mode(machine) == .pushToTalk)
    }

    @Test func pauseAndResumeKeepTheSession() {
        var machine = DictationMachine()
        handsFree(&machine)
        #expect(
            machine.handle(.pause, at: ms(1000)) == [
                .cancelTimers, .pauseCapture(2), .schedulePauseExpiry(after: .seconds(30 * 60)),
            ])
        #expect(machine.snapshot.active == ActiveSession(id: 2, mode: .handsFree, isPaused: true))
        let resumed = machine.handle(.pause, at: ms(11_000))
        #expect(resumed == [.cancelTimers, .resumeCapture(2), .scheduleCap(after: Self.cap - ms(700))])
        #expect(machine.snapshot.active?.id == 2)
        #expect(machine.snapshot.active?.isPaused == false)
    }

    @Test func keyDownWhilePausedFinalizes() {
        var machine = DictationMachine()
        handsFree(&machine)
        _ = machine.handle(.pause, at: ms(1000))
        #expect(machine.handle(Self.down, at: ms(2000)) == [.cancelTimers, .finish(2, holding: nil)])
    }

    @Test func pauseInPushToTalkDoesNothing() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(.pause, at: ms(500)).isEmpty)
        #expect(machine.snapshot.active?.isPaused == false)
    }

    @Test func escapeAfterMinimumHoldKeepsTheTranscript() {
        var machine = DictationMachine()
        handsFree(&machine)
        #expect(
            machine.handle(.escape, at: ms(3300)) == [
                .cancelTimers, .cancelKeepingTranscript(2), .signal(.settled(2, .cancelled)),
            ])
        #expect(machine.snapshot.isIdle)
    }

    @Test func escapeWhilePausedKeepsTheTranscript() {
        var machine = DictationMachine()
        handsFree(&machine)
        _ = machine.handle(.pause, at: ms(1000))
        #expect(machine.handle(.escape, at: ms(2000)).contains(.cancelKeepingTranscript(2)))
    }

    @Test func escapeUnderMinimumHoldCancels() {
        var machine = DictationMachine()
        _ = machine.handle(.toggle, at: ms(0))
        #expect(
            machine.handle(.escape, at: ms(299)) == [.cancelTimers, .cancel(1), .signal(.settled(1, .cancelled))])
    }

    @Test func escapeWhileFinalizingKeepsTheTranscript() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(1000))
        #expect(
            machine.handle(.escape, at: ms(1050)) == [.cancelKeepingTranscript(1), .signal(.settled(1, .cancelled))])
        #expect(machine.snapshot.isIdle)
        #expect(machine.handle(.settled(1, .inserted(.verified)), at: ms(1200)).isEmpty)
    }

    @Test func sixtyMinuteCapExcludesPausedTime() {
        var machine = DictationMachine()
        _ = machine.handle(.toggle, at: .zero)
        _ = machine.handle(.pause, at: minutes(40))
        #expect(machine.handle(.pause, at: minutes(50)).contains(.scheduleCap(after: minutes(20))))
        #expect(machine.handle(.capReached, at: minutes(69)).isEmpty)
        #expect(machine.handle(.capReached, at: minutes(70)) == [.cancelTimers, .finish(1, holding: nil)])
    }

    @Test func pauseExpiryHoldsTheText() {
        var machine = DictationMachine()
        _ = machine.handle(.toggle, at: .zero)
        _ = machine.handle(.pause, at: minutes(5))
        #expect(machine.handle(.pauseExpired, at: minutes(34)).isEmpty)
        #expect(machine.handle(.pauseExpired, at: minutes(35)) == [.cancelTimers, .finish(1, holding: .pausedTooLong)])
    }

    @Test func captureLostInsertsWhatWasCaptured() {
        var machine = DictationMachine()
        handsFree(&machine)
        #expect(machine.handle(.captureLost, at: ms(5000)) == [.cancelTimers, .finish(2, holding: nil)])
    }

    @Test func sleepInterrupts() {
        var machine = DictationMachine()
        handsFree(&machine)
        #expect(machine.handle(.sleep, at: ms(5000)) == [.cancelTimers, .finish(2, holding: .interrupted)])
        #expect(machine.handle(.sleep, at: ms(5001)).isEmpty)
    }

    @Test func keyDownWhileFinalizingStartsTheNextSession() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(1000))
        #expect(machine.handle(Self.down, at: ms(1050)) == started(2, .pushToTalk))
        _ = machine.handle(Self.up, at: ms(3000))
        #expect(machine.snapshot.finalizing == [1, 2])
    }

    @Test func backToBackSessionsKeepTheirOrder() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(1000))
        _ = machine.handle(Self.down, at: ms(1050))
        _ = machine.handle(Self.up, at: ms(2000))
        let settled1 = machine.handle(.settled(1, .inserted(.verified)), at: ms(2100))
        #expect(settled1 == [.signal(.settled(1, .inserted(.verified)))])
        #expect(machine.snapshot.finalizing == [2])
        let settled2 = machine.handle(.settled(2, .inserted(.unverified)), at: ms(2200))
        #expect(settled2 == [.signal(.settled(2, .inserted(.unverified)))])
        #expect(machine.snapshot.isIdle)
    }

    @Test func keyDownAfterAnOutcomeStartsAtOnce() {
        var machine = DictationMachine()
        _ = machine.handle(Self.down, at: ms(0))
        _ = machine.handle(Self.up, at: ms(1000))
        _ = machine.handle(.settled(1, .failed(.nothingHeard)), at: ms(1300))
        #expect(machine.handle(Self.down, at: ms(1400)) == started(2, .pushToTalk))
    }

    @Test func settledForAnUnknownSessionIsIgnored() {
        var machine = DictationMachine()
        #expect(machine.handle(.settled(7, .cancelled), at: ms(0)).isEmpty)
    }

    // MARK: Voice commands (add-voice-commands D1)

    private static let joined = MachineInput.commandJoined(at: 0)

    /// A push-to-talk hold that became command 1 at 100 ms.
    private func command(_ machine: inout DictationMachine) {
        _ = machine.handle(Self.down, at: ms(0))
        #expect(machine.handle(Self.joined, at: ms(100)) == [.beginCommand(1)])
        #expect(machine.snapshot.active?.isCommand == true)
    }

    @Test func aHoldBecomesACommandOnlyInItsFirstSecond() {
        for (time, becomes) in [(0, true), (999, true), (1_000, true), (1_001, false), (30_000, false)] {
            var machine = DictationMachine()
            _ = machine.handle(Self.down, at: ms(0))
            #expect(machine.handle(Self.joined, at: ms(time)) == (becomes ? [.beginCommand(1)] : []))
            #expect(machine.snapshot.active?.isCommand == becomes)
            #expect(machine.handle(Self.up, at: ms(60_000)) == [.cancelTimers, .finish(1, holding: nil)])
        }
    }

    @Test func aCommandBeginsOnce() {
        var machine = DictationMachine()
        command(&machine)
        #expect(machine.handle(Self.joined, at: ms(200)).isEmpty)
    }

    @Test func aChordHoldCanBecomeACommand() {
        var machine = DictationMachine()
        _ = machine.handle(Self.chordDown, at: ms(0))
        #expect(machine.handle(Self.joined, at: ms(50)) == [.beginCommand(1)])
    }

    @Test func lockedPausedAndEndedSessionsNeverBecomeCommands() {
        var idle = DictationMachine()
        #expect(idle.handle(Self.joined, at: ms(0)).isEmpty)

        var locked = DictationMachine()
        _ = locked.handle(Self.down, at: ms(0))
        _ = locked.handle(Self.up, at: ms(100))
        _ = locked.handle(Self.down, at: ms(300))
        #expect(locked.handle(Self.joined, at: ms(310)).isEmpty)
        #expect(mode(locked) == .handsFree)

        var spaced = DictationMachine()
        _ = spaced.handle(Self.down, at: ms(0))
        _ = spaced.handle(.space, at: ms(100))
        #expect(spaced.handle(Self.joined, at: ms(200)).isEmpty)

        var toggled = DictationMachine()
        _ = toggled.handle(.toggle, at: ms(0))
        #expect(toggled.handle(Self.joined, at: ms(10)).isEmpty)
        // The press that ends a toggle session is not a command either.
        _ = toggled.handle(Self.down, at: ms(500))
        #expect(toggled.handle(Self.joined, at: ms(510)).isEmpty)
        #expect(toggled.snapshot.active == nil)
    }

    @Test func anyOtherKeyCancelsACommandAtAnyTime() {
        for time in [150, 5_000] {
            var machine = DictationMachine()
            command(&machine)
            #expect(
                machine.handle(Self.other, at: ms(time)) == [
                    .cancelTimers, .cancel(1), .signal(.settled(1, .discarded)),
                ])
            #expect(machine.handle(Self.up, at: ms(time + 50)).isEmpty)
        }
    }

    @Test func aShortCommandIsNoTap() {
        for behavior in DictationKeyBehavior.allCases {
            var machine = DictationMachine(configuration: .init(keyBehavior: behavior))
            command(&machine)
            #expect(
                machine.handle(Self.up, at: ms(200)) == [
                    .cancelTimers, .cancel(1), .signal(.settled(1, .discarded)),
                ])
            #expect(machine.snapshot.isIdle)
            _ = machine.handle(Self.down, at: ms(300))
            #expect(mode(machine) == .pushToTalk)
            #expect(machine.snapshot.active?.isCommand == false)
        }
    }

    @Test func spaceDoesNotLockACommand() {
        var machine = DictationMachine()
        command(&machine)
        #expect(machine.handle(.space, at: ms(500)).isEmpty)
        #expect(mode(machine) == .pushToTalk)
        #expect(machine.handle(Self.up, at: ms(800)) == [.cancelTimers, .finish(1, holding: nil)])
    }

    @Test func escapeAndSleepKeepNothingOfACommand() {
        for input in [MachineInput.escape, .sleep] {
            var machine = DictationMachine()
            command(&machine)
            #expect(
                machine.handle(input, at: ms(2_000)) == [
                    .cancelTimers, .cancel(1), .signal(.settled(1, .cancelled)),
                ])
        }
    }
}
