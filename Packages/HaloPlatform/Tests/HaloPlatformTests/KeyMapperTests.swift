import Carbon.HIToolbox
import CoreGraphics
import HaloPlatform
import Testing

/// Key events built by hand; no tap is created.
struct KeyMapperTests {
    private static let fn = CGKeyCode(kVK_Function)
    private static let rightOption = CGKeyCode(kVK_RightOption)
    private static let leftOption = CGKeyCode(kVK_Option)
    private static let rightCommand = CGKeyCode(kVK_RightCommand)
    private static let control = CGKeyCode(kVK_Control)
    private static let space = CGKeyCode(kVK_Space)
    private static let upArrow = CGKeyCode(kVK_UpArrow)
    private static let letterA = CGKeyCode(kVK_ANSI_A)

    /// `.maskAlternate` plus the right or left device bit (`NX_DEVICERALTKEYMASK` 0x40, `L` 0x20).
    private static let rightOptionFlags = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
    private static let leftOptionFlags = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
    private static let rightCommandFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)

    private func flags(_ keyCode: CGKeyCode, _ flags: CGEventFlags, _ time: UInt64) -> KeyEvent {
        .flags(keyCode: keyCode, flags: flags, machTime: time)
    }

    private func down(_ keyCode: CGKeyCode, _ time: UInt64, isRepeat: Bool = false) -> KeyEvent {
        .keyDown(keyCode: keyCode, flags: [], isRepeat: isRepeat, machTime: time)
    }

    @Test func fnDownAndUp() {
        var mapper = KeyMapper()
        #expect(mapper.map(flags(Self.fn, .maskSecondaryFn, 10)) == .input(.keyDown(at: 10, chord: false)))
        #expect(mapper.isHeld)
        #expect(mapper.map(flags(Self.fn, [], 20)) == .input(.keyUp(at: 20)))
        #expect(!mapper.isHeld)
    }

    @Test func rightOptionDownAndUp() {
        var mapper = KeyMapper(key: .rightOption)
        #expect(mapper.map(flags(Self.rightOption, Self.rightOptionFlags, 1)) == .input(.keyDown(at: 1, chord: false)))
        #expect(mapper.map(flags(Self.rightOption, [], 2)) == .input(.keyUp(at: 2)))
    }

    @Test func rightCommandDownAndUp() {
        var mapper = KeyMapper(key: .rightCommand)
        #expect(
            mapper.map(flags(Self.rightCommand, Self.rightCommandFlags, 1)) == .input(.keyDown(at: 1, chord: false)))
        #expect(mapper.map(flags(Self.rightCommand, [], 2)) == .input(.keyUp(at: 2)))
    }

    @Test func leftOptionIgnoredWhenRightOptionSelected() {
        var mapper = KeyMapper(key: .rightOption)
        #expect(mapper.map(flags(Self.leftOption, Self.leftOptionFlags, 1)) == .none)
        #expect(!mapper.isHeld)
        #expect(mapper.map(flags(Self.leftOption, [], 2)) == .none)
    }

    @Test func fnIgnoredWhenAnotherKeySelected() {
        var mapper = KeyMapper(key: .rightCommand)
        #expect(mapper.map(flags(Self.fn, .maskSecondaryFn, 1)) == .none)
    }

    @Test func chordDownAndUp() {
        var mapper = KeyMapper(controlOption: true)
        #expect(mapper.map(flags(Self.control, .maskControl, 1)) == .none)
        #expect(
            mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 2))
                == .input(.keyDown(at: 2, chord: true)))
        #expect(mapper.chordHeld)
        #expect(mapper.map(flags(Self.control, .maskAlternate, 3)) == .input(.keyUp(at: 3)))
        #expect(mapper.map(flags(Self.leftOption, [], 4)) == .none)
    }

    /// ⌃⌥⌘0 to ⌃⌥⌘3 and any chord with ⇧ are menu chords, never the dictation chord, whichever modifier lands
    /// first (add-notes-live-editing D15).
    @Test(arguments: [CGEventFlags.maskCommand, .maskShift])
    func chordWithCommandOrShiftIsNotTheChord(widener: CGEventFlags) {
        let key = widener == .maskCommand ? CGKeyCode(kVK_Command) : CGKeyCode(kVK_Shift)
        // The wider modifier first: the chord never goes down, and the digit is not a dictation key.
        var first = KeyMapper(controlOption: true)
        #expect(first.map(flags(key, widener, 1)) == .none)
        #expect(first.map(flags(Self.control, widener.union(.maskControl), 2)) == .none)
        #expect(first.map(flags(Self.leftOption, widener.union([.maskControl, .maskAlternate]), 3)) == .none)
        #expect(!first.isHeld)
        #expect(first.map(down(CGKeyCode(kVK_ANSI_1), 4)) == .none)
        // Letting go of the wider modifier first leaves Control and Option spent.
        #expect(first.map(flags(key, [.maskControl, .maskAlternate], 5)) == .none)
        #expect(!first.isHeld)
        // Control and Option first: the wider modifier joining is `chordWidened` (once per join), never a key-up (a
        // key-up within the minimum hold is a tap, which locks or toggles); the chord stays held, as before.
        var last = KeyMapper(controlOption: true)
        _ = last.map(flags(Self.control, .maskControl, 1))
        #expect(
            last.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 2)) == .input(.keyDown(at: 2, chord: true)))
        #expect(last.map(flags(key, widener.union([.maskControl, .maskAlternate]), 3)) == .input(.chordWidened(at: 3)))
        #expect(last.isHeld)
        // A second wider modifier while one is down is not another join.
        let other = widener == .maskCommand ? CGEventFlags.maskShift : .maskCommand
        #expect(last.map(flags(Self.shift, widener.union(other).union([.maskControl, .maskAlternate]), 4)) == .none)
        #expect(last.map(flags(key, [.maskControl, .maskAlternate], 5)) == .none)
        #expect(last.map(flags(Self.leftOption, .maskControl, 6)) == .input(.keyUp(at: 6)))
        #expect(
            last.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 7)) == .input(.keyDown(at: 7, chord: true)))
        // With Control and Option as the key itself.
        var own = KeyMapper(key: .controlOption)
        #expect(own.map(flags(key, widener, 1)) == .none)
        #expect(own.map(flags(Self.leftOption, widener.union([.maskControl, .maskAlternate]), 2)) == .none)
        #expect(!own.isHeld)
    }

    /// The mapper feeding the machine (add-notes-live-editing D15), as the run audit's round 2 probe does.
    private func run(_ events: [(KeyEvent, Int)]) -> DictationMachine {
        var mapper = KeyMapper(controlOption: true)
        var machine = DictationMachine()
        for (event, ms) in events {
            if case .input(let input) = mapper.map(event) { _ = machine.handle(input, at: .milliseconds(ms)) }
        }
        return machine
    }

    private static let command = CGKeyCode(kVK_Command)
    private static let shift = CGKeyCode(kVK_Shift)
    private static let co: CGEventFlags = [.maskControl, .maskAlternate]

    /// ⌃⌥⌘1 pressed ⌃⌥ first within the double-tap window of a bare ⌃⌥ tap: the hands-free session that press
    /// locked is discarded as ⌘ joins, and nothing keeps running.
    @Test func headingChordAfterATapLeavesNoDictation() {
        let machine = run([
            (flags(Self.control, .maskControl, 0), 0), (flags(Self.leftOption, Self.co, 10), 10),
            (flags(Self.leftOption, .maskControl, 110), 110), (flags(Self.control, [], 120), 120),
            (flags(Self.control, .maskControl, 400), 400), (flags(Self.leftOption, Self.co, 410), 410),
            (flags(Self.command, Self.co.union(.maskCommand), 430), 430),
            (down(CGKeyCode(kVK_ANSI_1), 450), 450), (flags(Self.command, Self.co, 500), 500),
            (flags(Self.leftOption, .maskControl, 510), 510), (flags(Self.control, [], 520), 520),
        ])
        #expect(machine.snapshot.active == nil)
        // A plain ⌃⌥ tap right after does not lock: the discarded chord left no tap behind.
        let after = run([
            (flags(Self.control, .maskControl, 400), 400), (flags(Self.leftOption, Self.co, 410), 410),
            (flags(Self.command, Self.co.union(.maskCommand), 430), 430), (flags(Self.command, Self.co, 440), 440),
            (flags(Self.leftOption, .maskControl, 450), 450), (flags(Self.control, [], 460), 460),
            (flags(Self.control, .maskControl, 600), 600), (flags(Self.leftOption, Self.co, 610), 610),
        ])
        #expect(after.snapshot.active?.mode == .pushToTalk)
    }

    /// A ⇧ or ⌘ tap 3 s into a ⌃⌥ hold does nothing, as before this change: the hold goes on and its release ends
    /// the dictation normally.
    @Test(arguments: [CGEventFlags.maskShift, .maskCommand])
    func aLateWidenerTapKeepsTheHold(widener: CGEventFlags) {
        let key = widener == .maskShift ? Self.shift : Self.command
        let held = run([
            (flags(Self.control, .maskControl, 0), 0), (flags(Self.leftOption, Self.co, 10), 10),
            (flags(key, Self.co.union(widener), 3_000), 3_000), (flags(key, Self.co, 3_100), 3_100),
        ])
        #expect(held.snapshot.active?.mode == .pushToTalk)
        var machine = held
        _ = machine.handle(.keyUp(at: 0), at: .milliseconds(4_000))
        #expect(machine.snapshot.active == nil)
        #expect(machine.snapshot.finalizing == [1])
    }

    /// The machine discards only a session a chord press started: `chordWidened` after a non-chord press does nothing.
    @Test func widenedLeavesANonChordSession() {
        var machine = DictationMachine()
        _ = machine.handle(.keyDown(at: 0, chord: false), at: .milliseconds(0))
        #expect(machine.handle(.chordWidened(at: 0), at: .milliseconds(100)).isEmpty)
        #expect(machine.snapshot.active?.mode == .pushToTalk)
    }

    /// ⌘ joining within the minimum hold of a push-to-talk chord discards it; with Fn as the key, ⌘ changes nothing.
    @Test func anEarlyWidenerDiscardsOnlyAChordSession() {
        let chord = run([
            (flags(Self.control, .maskControl, 0), 0), (flags(Self.leftOption, Self.co, 10), 10),
            (flags(Self.command, Self.co.union(.maskCommand), 200), 200),
        ])
        #expect(chord.snapshot.active == nil)
        #expect(chord.snapshot.finalizing.isEmpty)
        let fn = run([
            (flags(Self.fn, .maskSecondaryFn, 0), 0),
            (flags(Self.command, [.maskSecondaryFn, .maskCommand], 100), 100),
        ])
        #expect(fn.snapshot.active?.mode == .pushToTalk)
    }

    /// A ⌘ or ⇧ key-up while a dictation key other than the chord is held changes nothing.
    @Test func wideningWithoutTheChordIsNotAKey() {
        var mapper = KeyMapper(controlOption: true)
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 0))
        #expect(mapper.map(flags(CGKeyCode(kVK_Command), [.maskSecondaryFn, .maskCommand], 1)) == .none)
        #expect(mapper.keyHeld)
    }

    @Test func chordOffByDefault() {
        var mapper = KeyMapper()
        #expect(mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 1)) == .none)
    }

    @Test func chordIgnoredWithVoiceOver() {
        var mapper = KeyMapper(controlOption: true, voiceOverRunning: true)
        #expect(mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 1)) == .none)
        #expect(!mapper.isHeld)
    }

    @Test func anyKeyDuringChordHoldIsOtherKeyAtAnyTime() {
        var mapper = KeyMapper(controlOption: true)
        _ = mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 0))
        // Ten seconds of mach ticks later, still discarded by the machine (D5).
        #expect(mapper.map(down(CGKeyCode(kVK_LeftArrow), 240_000_000)) == .input(.otherKey(at: 240_000_000)))
        #expect(mapper.map(down(Self.space, 240_000_100)) == .input(.otherKey(at: 240_000_100)))
    }

    @Test func otherKeyDuringFnHold() {
        var mapper = KeyMapper()
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 0))
        #expect(mapper.map(down(Self.upArrow, 5)) == .input(.otherKey(at: 5)))
        #expect(mapper.map(.keyUp(keyCode: Self.upArrow, machTime: 6)) == .none)
    }

    @Test func keysWithoutAHoldMapToNothing() {
        var mapper = KeyMapper()
        #expect(mapper.map(down(Self.letterA, 1)) == .none)
    }

    @Test func keyRepeatIgnored() {
        var mapper = KeyMapper()
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 0))
        #expect(mapper.map(down(Self.letterA, 5, isRepeat: true)) == .none)
    }

    @Test func spaceUnderFnMapsToNothing() {
        var mapper = KeyMapper()
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 0))
        #expect(mapper.map(down(Self.space, 5)) == .none)
        #expect(mapper.isHeld)
    }

    @Test func spaceUnderRightOptionIsOtherKey() {
        var mapper = KeyMapper(key: .rightOption)
        _ = mapper.map(flags(Self.rightOption, Self.rightOptionFlags, 0))
        #expect(mapper.map(down(Self.space, 5)) == .input(.otherKey(at: 5)))
    }

    @Test func tapDisabledIsAReconcileRequest() {
        var mapper = KeyMapper()
        #expect(mapper.map(.tapDisabled(.timeout)) == .reconcile)
        #expect(mapper.map(.tapDisabled(.userInput)) == .reconcile)
    }

    @Test func droppedFnUpProducesKeyUpOnReconcile() {
        var mapper = KeyMapper()
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 0))
        #expect(mapper.reconcile(flags: .maskSecondaryFn, at: 50).isEmpty)
        #expect(mapper.isHeld)
        #expect(mapper.reconcile(flags: [], at: 100) == [.keyUp(at: 100)])
        #expect(!mapper.isHeld)
        #expect(mapper.reconcile(flags: [], at: 150).isEmpty)
    }

    /// Inside the tap callback the combined state lags one event (task 3.4): reconciling
    /// before each event's mapping never releases the key that event pressed.
    @Test func reconcileBeforeMappingToleratesLaggingFlags() {
        var mapper = KeyMapper()
        let press = flags(Self.fn, .maskSecondaryFn, 10)
        #expect(mapper.reconcile(flags: [], at: 10).isEmpty)
        #expect(mapper.map(press) == .input(.keyDown(at: 10, chord: false)))
        #expect(mapper.reconcile(flags: .maskSecondaryFn, at: 20).isEmpty)
        #expect(mapper.map(down(Self.letterA, 20)) == .input(.otherKey(at: 20)))
    }

    @Test func droppedFnUpIsReleasedByTheNextModifierChange() {
        var mapper = KeyMapper()
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 0))
        #expect(mapper.map(flags(CGKeyCode(kVK_Shift), .maskShift, 30)) == .input(.keyUp(at: 30)))
    }

    @Test func droppedChordUpProducesKeyUpOnReconcile() {
        var mapper = KeyMapper(controlOption: true)
        _ = mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 0))
        #expect(mapper.reconcile(flags: .maskControl, at: 9) == [.keyUp(at: 9)])
    }

    // MARK: Control and Option as the key (add-onboarding-shortcuts D2)

    @Test func controlOptionKeyHeldIsAChordSession() {
        var mapper = KeyMapper(key: .controlOption)
        #expect(mapper.map(flags(Self.control, .maskControl, 0)) == .none)
        #expect(
            mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 1))
                == .input(.keyDown(at: 1, chord: true)))
        #expect(!mapper.keyHeld)
        #expect(mapper.chordHeld)
        // 800 ms of mach ticks (24 MHz) later, Option is released first.
        #expect(mapper.map(flags(Self.leftOption, .maskControl, 19_200_001)) == .input(.keyUp(at: 19_200_001)))
        #expect(mapper.map(flags(Self.control, [], 19_200_002)) == .none)
        #expect(!mapper.isHeld)
    }

    @Test func fnIgnoredWhenControlOptionIsTheKey() {
        var mapper = KeyMapper(key: .controlOption)
        #expect(mapper.map(flags(Self.fn, .maskSecondaryFn, 1)) == .none)
        #expect(!mapper.isHeld)
        #expect(mapper.map(flags(Self.fn, [], 2)) == .none)
    }

    @Test func controlOptionKeyIgnoredWithVoiceOver() {
        var mapper = KeyMapper(key: .controlOption, voiceOverRunning: true)
        #expect(mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 1)) == .none)
        #expect(!mapper.isHeld)
    }

    @Test func reconcileReleasesTheControlOptionKey() {
        var mapper = KeyMapper(key: .controlOption)
        _ = mapper.map(flags(Self.leftOption, [.maskControl, .maskAlternate], 0))
        #expect(mapper.reconcile(flags: [.maskControl, .maskAlternate], at: 5).isEmpty)
        #expect(mapper.reconcile(flags: .maskAlternate, at: 9) == [.keyUp(at: 9)])
        #expect(!mapper.isHeld)
    }

    @Test func isDownReadsEachKey() {
        #expect(DictationKey.fn.isDown(in: .maskSecondaryFn))
        #expect(!DictationKey.fn.isDown(in: [.maskControl, .maskAlternate]))
        #expect(DictationKey.rightOption.isDown(in: Self.rightOptionFlags))
        #expect(!DictationKey.rightOption.isDown(in: Self.leftOptionFlags))
        #expect(DictationKey.rightCommand.isDown(in: Self.rightCommandFlags))
        let leftCommandFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08)
        #expect(!DictationKey.rightCommand.isDown(in: leftCommandFlags))
        #expect(DictationKey.controlOption.isDown(in: [.maskControl, .maskAlternate]))
        #expect(DictationKey.controlOption.isDown(in: [.maskControl, .maskAlternate, .maskShift]))
        #expect(!DictationKey.controlOption.isDown(in: .maskControl))
        #expect(!DictationKey.controlOption.isDown(in: Self.leftOptionFlags))
        #expect(!DictationKey.controlOption.isDown(in: .maskSecondaryFn))
    }

    @Test func controlOptionDisplayName() {
        #expect(DictationKey.controlOption.displayName == "Control and Option")
        #expect(DictationKey(rawValue: "controlOption") == .controlOption)
    }

    @Test func keyChangeAppliesToTheNextEvent() {
        var mapper = KeyMapper()
        mapper.key = .rightCommand
        #expect(mapper.map(flags(Self.fn, .maskSecondaryFn, 1)) == .none)
        #expect(
            mapper.map(flags(Self.rightCommand, Self.rightCommandFlags, 2)) == .input(.keyDown(at: 2, chord: false)))
    }

    // MARK: Voice commands (add-voice-commands D1)

    private static let controlFlags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
    private static let rightControlFlags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x2000)
    private static let rightControl = CGKeyCode(kVK_RightControl)
    private static let chordFlags: CGEventFlags = [controlFlags, leftOptionFlags]

    private func commandMapper(_ key: DictationKey, controlOption: Bool = false, voiceOver: Bool = false) -> KeyMapper {
        var mapper = KeyMapper(key: key, controlOption: controlOption, voiceOverRunning: voiceOver)
        mapper.commandsEnabled = true
        return mapper
    }

    @Test(arguments: [
        (DictationKey.fn, fn, CGEventFlags.maskSecondaryFn), (.rightOption, rightOption, rightOptionFlags),
        (.rightCommand, rightCommand, rightCommandFlags),
    ])
    func controlMakesAHoldACommand(_ key: DictationKey, _ code: CGKeyCode, _ bits: CGEventFlags) {
        for (control, controlBits) in [(Self.control, Self.controlFlags), (Self.rightControl, Self.rightControlFlags)] {
            var second = commandMapper(key)
            #expect(second.map(flags(code, bits, 1)) == .input(.keyDown(at: 1, chord: false)))
            #expect(!second.commandHeld)
            #expect(second.map(flags(control, bits.union(controlBits), 2)) == .input(.commandJoined(at: 2)))
            // Letting Control go, and pressing it again, changes nothing while the key is held.
            #expect(second.map(flags(control, bits, 3)) == .none)
            #expect(second.commandHeld)
            #expect(second.map(flags(control, bits.union(controlBits), 4)) == .none)
            #expect(second.map(flags(code, controlBits, 5)) == .input(.keyUp(at: 5)))
            #expect(!second.commandHeld)

            var first = commandMapper(key)
            #expect(first.map(flags(control, controlBits, 1)) == .none)
            #expect(!first.commandHeld)
            #expect(first.map(flags(code, bits.union(controlBits), 2)) == .input(.keyDown(at: 2, chord: false)))
            #expect(first.commandHeld)
        }
    }

    /// Control is already down in the chord, so Command is the key that makes it a command.
    @Test(arguments: [DictationKey.controlOption, .fn])
    func commandMakesTheChordACommand(_ key: DictationKey) {
        var mapper = commandMapper(key, controlOption: true)
        _ = mapper.map(flags(Self.control, Self.controlFlags, 1))
        #expect(mapper.map(flags(Self.leftOption, Self.chordFlags, 2)) == .input(.keyDown(at: 2, chord: true)))
        #expect(!mapper.commandHeld)
        let all = Self.chordFlags.union(.maskCommand)
        #expect(mapper.map(flags(Self.command, all, 3)) == .input(.commandJoined(at: 3)))

        var first = commandMapper(key, controlOption: true)
        _ = first.map(flags(Self.command, .maskCommand, 1))
        _ = first.map(flags(Self.control, Self.controlFlags.union(.maskCommand), 2))
        #expect(first.map(flags(Self.leftOption, all, 3)) == .input(.keyDown(at: 3, chord: true)))
        #expect(first.commandHeld)
    }

    /// With voice commands on, ⌘ belongs to them and only ⇧ still makes Control and Option a menu chord; a digit after
    /// ⌃⌥⌘ (Heading 1 in a note) ends the command, so no dictation is left running (add-notes-live-editing D15).
    @Test func withCommandsOnOnlyShiftWidensTheChord() {
        var shifted = commandMapper(.fn, controlOption: true)
        _ = shifted.map(flags(Self.leftOption, Self.chordFlags, 1))
        #expect(
            shifted.map(flags(Self.shift, Self.chordFlags.union(.maskShift), 2)) == .input(.chordWidened(at: 2)))
        var first = commandMapper(.fn, controlOption: true)
        _ = first.map(flags(Self.shift, .maskShift, 1))
        #expect(first.map(flags(Self.leftOption, Self.chordFlags.union(.maskShift), 2)) == .none)
        #expect(!first.isHeld)

        var mapper = commandMapper(.fn, controlOption: true)
        var machine = DictationMachine()
        let all = Self.chordFlags.union(.maskCommand)
        for (event, ms) in [
            (flags(Self.leftOption, Self.chordFlags, 10), 10), (flags(Self.command, all, 30), 30),
            (down(CGKeyCode(kVK_ANSI_1), 50), 50),
        ] {
            if case .input(let input) = mapper.map(event) { _ = machine.handle(input, at: .milliseconds(ms)) }
        }
        #expect(machine.snapshot.active == nil)
        #expect(machine.snapshot.finalizing.isEmpty)
    }

    /// Right Option starts the hold, so Control adds a command even with the Control and Option chord on.
    @Test func rightOptionAndControlIsACommandNotTheChord() {
        var mapper = commandMapper(.rightOption, controlOption: true)
        #expect(mapper.map(flags(Self.rightOption, Self.rightOptionFlags, 1)) == .input(.keyDown(at: 1, chord: false)))
        let both = Self.rightOptionFlags.union(Self.controlFlags)
        #expect(mapper.map(flags(Self.control, both, 2)) == .input(.commandJoined(at: 2)))

        var first = commandMapper(.rightOption, controlOption: true)
        _ = first.map(flags(Self.control, Self.controlFlags, 1))
        #expect(first.map(flags(Self.rightOption, both, 2)) == .input(.keyDown(at: 2, chord: false)))
        #expect(first.commandHeld)
    }

    /// Control and Option are VoiceOver's keys: the chord and Right Option with Control stay free, Fn does not clash.
    @Test func voiceOverKeepsItsModifier() {
        var option = commandMapper(.rightOption, voiceOver: true)
        _ = option.map(flags(Self.rightOption, Self.rightOptionFlags, 1))
        #expect(option.map(flags(Self.control, Self.rightOptionFlags.union(Self.controlFlags), 2)) == .none)
        #expect(!option.commandHeld)

        var chord = commandMapper(.controlOption, voiceOver: true)
        _ = chord.map(flags(Self.control, Self.controlFlags, 1))
        #expect(chord.map(flags(Self.leftOption, Self.chordFlags, 2)) == .none)

        var fn = commandMapper(.fn, voiceOver: true)
        _ = fn.map(flags(Self.fn, .maskSecondaryFn, 1))
        #expect(
            fn.map(flags(Self.control, Self.controlFlags.union(.maskSecondaryFn), 2))
                == .input(.commandJoined(at: 2)))
    }

    @Test func withCommandsOffControlDoesNothing() {
        var mapper = KeyMapper()
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 1))
        #expect(mapper.map(flags(Self.control, Self.controlFlags.union(.maskSecondaryFn), 2)) == .none)
        #expect(!mapper.commandHeld)
        #expect(mapper.map(down(Self.space, 3)) == .none)
    }

    @Test func spaceIsAnotherKeyOnlyDuringACommand() {
        var mapper = commandMapper(.fn)
        _ = mapper.map(flags(Self.fn, .maskSecondaryFn, 1))
        #expect(mapper.map(down(Self.space, 2)) == .none)
        _ = mapper.map(flags(Self.control, Self.controlFlags.union(.maskSecondaryFn), 3))
        #expect(mapper.map(down(Self.space, 4)) == .input(.otherKey(at: 4)))
        _ = mapper.map(flags(Self.control, .maskSecondaryFn, 5))
        #expect(mapper.map(down(Self.space, 6)) == .input(.otherKey(at: 6)))
    }

    @Test func aReconciledReleaseForgetsTheCommand() {
        var mapper = commandMapper(.fn)
        _ = mapper.map(flags(Self.fn, Self.controlFlags.union(.maskSecondaryFn), 1))
        #expect(mapper.commandHeld)
        #expect(mapper.reconcile(flags: .maskControl, at: 2) == [.keyUp(at: 2)])
        #expect(!mapper.commandHeld)
        #expect(mapper.map(flags(Self.fn, .maskSecondaryFn, 3)) == .input(.keyDown(at: 3, chord: false)))
        #expect(!mapper.commandHeld)
    }
}
