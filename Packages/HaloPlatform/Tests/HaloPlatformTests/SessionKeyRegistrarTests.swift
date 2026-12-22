import Carbon.HIToolbox
import CoreGraphics
import HaloPlatform
import Testing

/// Records every register and unregister; registers nothing with macOS. A key in `refused` is refused, like a key
/// macOS will not register.
@MainActor
final class FakeRegistering: HotkeyRegistering {
    private(set) var registered: Set<SessionHotkey> = []
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var doubleRegistrations = 0
    private(set) var strayUnregistrations = 0
    var refused: Set<SessionHotkey> = []

    func register(_ key: SessionHotkey) -> Bool {
        registerCalls += 1
        if refused.contains(key) { return false }
        if !registered.insert(key).inserted { doubleRegistrations += 1 }
        return true
    }

    func unregister(_ key: SessionHotkey) {
        unregisterCalls += 1
        if registered.remove(key) == nil { strayUnregistrations += 1 }
    }
}

@MainActor
struct SessionKeyRegistrarTests {
    private func hotkeys(_ keys: Set<SessionKey>) -> Set<SessionHotkey> {
        Set(
            keys.map { key -> SessionHotkey in
                switch key {
                case .space: .fnSpace
                case .escape: .escape
                case .pause: KeyWorld.pauseChord
                case .dialLeft: .dialLeft
                case .dialRight: .dialRight
                case .dialUp: .dialUp
                case .dialDown: .dialDown
                case .dialReturn: .dialReturn
                }
            })
    }

    @Test func registeredHotkeysAreTheAppliedChords() {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        #expect(registrar.registeredHotkeys.isEmpty)
        registrar.apply([.escape, .pause])
        #expect(registrar.registeredHotkeys == [.escape, KeyWorld.pauseChord])
        #expect(registrar.registeredHotkeys == fake.registered)
        registrar.apply([.escape])
        #expect(registrar.registeredHotkeys == [.escape])
        registrar.apply([])
        #expect(registrar.registeredHotkeys.isEmpty)
    }

    @Test(arguments: HoldVariant.allCases)
    func registeredSetFollowsDesiredOverRandomEvents(variant: HoldVariant) {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        var mismatches = 0
        let world = KeyWorld(variant: variant, registrar: registrar, dropKeyUps: true) { world in
            if registrar.registered != world.desired || fake.registered != self.hotkeys(world.desired) {
                mismatches += 1
            }
        }
        world.run(steps: 10_000)
        world.releaseAllAndReconcile()
        world.endSessions()

        #expect(mismatches == 0)
        #expect(fake.doubleRegistrations == 0)
        #expect(fake.strayUnregistrations == 0)
        #expect(fake.registerCalls > 100, "the sequence registered session keys")
        #expect(world.machine.snapshot.isIdle)
        #expect(registrar.registered.isEmpty)
        #expect(fake.registered.isEmpty)
    }

    @Test func pressesMapBackToTheirKeys() {
        let registrar = SessionKeyRegistrar(FakeRegistering(), pauseChord: KeyWorld.pauseChord)
        registrar.apply([.escape, .pause])
        #expect(registrar.key(for: .escape) == .escape)
        #expect(registrar.key(for: KeyWorld.pauseChord) == .pause)
        #expect(registrar.key(for: .fnSpace) == nil)
    }

    // MARK: The pinned dial (improve-notch-island D17, task 11.3)

    private static let idle = MachineSnapshot()
    private static let holding = MachineSnapshot(active: ActiveSession(id: 1, mode: .pushToTalk), keyHeld: true)
    private static let locked = MachineSnapshot(active: ActiveSession(id: 1, mode: .handsFree), keyHeld: false)
    private static let dialSix: Set<SessionKey> = [.dialLeft, .dialRight, .dialUp, .dialDown, .dialReturn, .escape]

    private static func desired(_ snapshot: MachineSnapshot, pinned: Bool) -> Set<SessionKey> {
        SessionKeys.desired(for: snapshot, keySpace: true, key: .fn, chordHeld: false, dialPinned: pinned)
    }

    /// Space cancels a voice command like any other key, so it is never registered for one (add-voice-commands D1).
    @Test func aCommandRegistersOnlyEscape() {
        var command = Self.holding
        #expect(Self.desired(command, pinned: false) == [.space, .escape])
        command.active?.isCommand = true
        #expect(Self.desired(command, pinned: false) == [.escape])
    }

    @Test func nothingNewIsDesiredUnlessPinned() {
        for snapshot in [Self.idle, Self.holding, Self.locked] {
            let unpinned = Self.desired(snapshot, pinned: false)
            #expect(unpinned == SessionKeys.desired(for: snapshot, keySpace: true, key: .fn, chordHeld: false))
            #expect(unpinned.isDisjoint(with: SessionKey.dialKeys))
        }
        #expect(Self.desired(Self.idle, pinned: false).isEmpty)
    }

    @Test func pinnedDesiresTheSixKeysWithEscOnce() {
        #expect(Self.desired(Self.idle, pinned: true) == Self.dialSix)
        // A dictation that also wants Esc shares the one registration.
        #expect(Self.desired(Self.locked, pinned: true) == Self.dialSix.union([.pause]))
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        registrar.apply(Self.desired(Self.locked, pinned: true))
        #expect(fake.registered == self.hotkeys(Self.dialSix.union([.pause])))
        #expect(fake.doubleRegistrations == 0)
    }

    @Test func unpinningUnregistersTheDialKeysAndKeepsEscOnlyForADictation() {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        registrar.apply(Self.desired(Self.locked, pinned: true))
        registrar.apply(Self.desired(Self.locked, pinned: false))
        // Synchronous: gone when `apply` returns.
        #expect(fake.registered == [.escape, KeyWorld.pauseChord])
        #expect(registrar.registered == [.escape, .pause])
        registrar.apply(Self.desired(Self.idle, pinned: true))
        registrar.apply(Self.desired(Self.idle, pinned: false))
        #expect(fake.registered.isEmpty)
        #expect(registrar.registered.isEmpty)
        #expect(fake.strayUnregistrations == 0)
    }

    @Test func aRefusedKeyIsNotConsumedAndIsRetriedAtTheNextApply() {
        let fake = FakeRegistering()
        fake.refused = [.dialReturn]
        let registrar = SessionKeyRegistrar(fake, pauseChord: nil)
        registrar.apply(Self.desired(Self.idle, pinned: true))
        #expect(!registrar.registered.contains(.dialReturn))
        #expect(registrar.key(for: .dialReturn) == nil)
        #expect(registrar.registered == Self.dialSix.subtracting([.dialReturn]))
        fake.refused = []
        registrar.apply(Self.desired(Self.idle, pinned: true))
        #expect(registrar.registered == Self.dialSix)
        #expect(registrar.key(for: .dialReturn) == .dialReturn)
    }

    @Test func escClosesAPinnedDialAndCancelsOtherwise() {
        #expect(SessionKeys.route(.escape, dialPinned: true) == .dial(.close))
        #expect(SessionKeys.route(.escape, dialPinned: false) == .cancel)
        #expect(SessionKeys.route(.dialLeft, dialPinned: true) == .dial(.left))
        #expect(SessionKeys.route(.dialRight, dialPinned: true) == .dial(.right))
        #expect(SessionKeys.route(.dialUp, dialPinned: true) == .dial(.up))
        #expect(SessionKeys.route(.dialDown, dialPinned: true) == .dial(.down))
        #expect(SessionKeys.route(.dialReturn, dialPinned: true) == .dial(.activate))
        #expect(SessionKeys.route(.space, dialPinned: true) == .lockHandsFree)
        #expect(SessionKeys.route(.pause, dialPinned: true) == .pause)
    }

    @Test func onlyBareEscArrowsAndReturnArePinnedKeys() {
        let arrows = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
        // Arrow events carry the Fn and numeric pad bits; they still count as bare.
        for code in arrows {
            #expect(SessionKeys.isPinnedDialKey(keyCode: CGKeyCode(code), flags: [.maskSecondaryFn, .maskNumericPad]))
        }
        #expect(SessionKeys.isPinnedDialKey(keyCode: CGKeyCode(kVK_Return), flags: []))
        #expect(SessionKeys.isPinnedDialKey(keyCode: CGKeyCode(kVK_Escape), flags: []))
        #expect(!SessionKeys.isPinnedDialKey(keyCode: CGKeyCode(kVK_ANSI_A), flags: []))
        #expect(!SessionKeys.isPinnedDialKey(keyCode: CGKeyCode(kVK_LeftArrow), flags: .maskShift))
        #expect(!SessionKeys.isPinnedDialKey(keyCode: CGKeyCode(kVK_Return), flags: .maskCommand))
    }

    /// The controller over fakes: a pinned capturing dial's first Esc closes the dial, the second cancels; any other
    /// key-down closes it through the listen-only key tap; unpinning leaves only the dictation's keys.
    @Test func thePinnedDialThroughTheController() async {
        let rig = DictationRig()
        defer { withExtendedLifetime(rig) {} }
        unowned let controller = rig.controller!
        var keys: [DialKey] = []
        // The renderer's part: a close unpins.
        controller.onDialKey = { [unowned controller] key in
            keys.append(key)
            if key == .close { controller.setDialPinned(false) }
        }
        controller.startListening()
        controller.setDialPinned(true)
        #expect(rig.hotkeys.registered == self.hotkeys(Self.dialSix))
        #expect(rig.source.counts.keyTapStarts == 1)
        rig.hotkeys.press(.dialRight)
        rig.hotkeys.press(.dialReturn)
        #expect(keys == [.right, .activate])
        // Another key: the tap sees it, the dial closes, the keys and the tap go.
        rig.otherKey(CGKeyCode(kVK_ANSI_A))
        #expect(await eventually { keys.last == .close })
        #expect(rig.hotkeys.registered.isEmpty)
        #expect(rig.source.counts.keyTapStops == 1)
        // Pinned over a dictation: Esc closes the dial, then cancels.
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        controller.setDialPinned(true)
        keys = []
        rig.escape()
        #expect(keys == [.close])
        #expect(await rig.waitForListening())
        #expect(rig.hotkeys.registered.contains(.escape))
        #expect(rig.hotkeys.registered.isDisjoint(with: self.hotkeys(SessionKey.dialKeys)))
        rig.escape()
        #expect(keys == [.close])
        #expect(await rig.waitFor { if case .listening = $0 { false } else { true } })
    }

    @Test func changedPauseChordIsReplacedAtTheNextApply() {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        registrar.apply([.pause])
        let other = SessionHotkey(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: UInt32(controlKey | optionKey))
        registrar.pauseChord = other
        registrar.apply([.pause])
        #expect(fake.registered == [other])
        registrar.pauseChord = nil
        registrar.apply([.pause])
        #expect(fake.registered.isEmpty)
        #expect(registrar.registered.isEmpty)
    }
}
