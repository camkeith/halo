import Carbon.HIToolbox
import CoreGraphics
import HaloPlatform

/// SplitMix64: a small seeded generator, so the randomized sequences repeat exactly.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// The hold a randomized run presses: one of the dictation keys, or Fn plus the Control and
/// Option chord.
enum HoldVariant: CaseIterable, Sendable {
    case fn, rightOption, rightCommand, chord

    var key: DictationKey {
        switch self {
        case .fn, .chord: .fn
        case .rightOption: .rightOption
        case .rightCommand: .rightCommand
        }
    }
}

/// A simulated keyboard that drives the real `KeyMapper`, `DictationMachine`, `SessionKeys`
/// and, when given, `SessionKeyRegistrar` with random events from a fixed seed. `physical` is
/// what `flagsState` would report; key-ups can be dropped before they reach the mapper.
/// Carbon session keys fire only while registered and physically pressed, like Carbon.
@MainActor
final class KeyWorld {
    static let seed: UInt64 = 0x4841_4C4F
    static let pauseChord = SessionHotkey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | shiftKey))

    private var rng = SplitMix64(state: KeyWorld.seed)
    private(set) var mapper: KeyMapper
    private(set) var machine = DictationMachine()
    let variant: HoldVariant
    let registrar: SessionKeyRegistrar?
    private let dropKeyUps: Bool
    /// Called after every event and every machine transition.
    private let check: (KeyWorld) -> Void
    /// Called right after the reconcile that precedes each delivered event, with the flags it used.
    private let checkAfterReconcile: (KeyWorld, CGEventFlags) -> Void

    private(set) var physical: CGEventFlags = []
    private var now: Duration = .zero
    private var tick: UInt64 = 0

    init(
        variant: HoldVariant, registrar: SessionKeyRegistrar? = nil, dropKeyUps: Bool,
        check: @escaping (KeyWorld) -> Void,
        checkAfterReconcile: @escaping (KeyWorld, CGEventFlags) -> Void = { _, _ in }
    ) {
        self.variant = variant
        self.registrar = registrar
        self.dropKeyUps = dropKeyUps
        self.check = check
        self.checkAfterReconcile = checkAfterReconcile
        mapper = KeyMapper(key: variant.key, controlOption: variant == .chord)
    }

    var desired: Set<SessionKey> {
        SessionKeys.desired(for: machine.snapshot, keySpace: true, key: variant.key, chordHeld: mapper.chordHeld)
    }

    /// The keys Carbon would fire for: the registrar's, or the desired set without one.
    private var carbonKeys: Set<SessionKey> { registrar?.registered ?? desired }

    func run(steps: Int) {
        for _ in 0..<steps { step() }
    }

    /// Releases everything with every key-up dropped, then runs one reconcile.
    func releaseAllAndReconcile() {
        advance()
        physical = []
        feed(mapper.reconcile(flags: physical, at: tick))
    }

    /// Presses Esc until no session is listening, paused or finalizing.
    func endSessions() {
        for _ in 0..<3 where !machine.snapshot.isIdle { feed([.escape]) }
    }

    // MARK: Steps

    private func step() {
        advance()
        switch Int.random(in: 0..<10, using: &rng) {
        case 0, 1: toggleKey()
        case 2: variant == .chord ? toggleChord() : toggleKey()
        case 3:
            let code = CGKeyCode([kVK_UpArrow, kVK_ANSI_A, kVK_LeftArrow].randomElement(using: &rng)!)
            deliver(.keyDown(keyCode: code, flags: physical, isRepeat: false, machTime: tick))
        case 4:
            if carbonKeys.contains(.space) && physical.contains(.maskSecondaryFn) {
                feed([.space])
            } else {
                deliver(.keyDown(keyCode: CGKeyCode(kVK_Space), flags: physical, isRepeat: false, machTime: tick))
            }
        case 5: if carbonKeys.contains(.escape) { feed([.escape]) }
        case 6: if carbonKeys.contains(.pause) { feed([.pause]) }
        case 7: feed([.toggle])
        case 8: deliver(.tapDisabled(.timeout))
        default: controllerInput()
        }
        settle()
    }

    private func controllerInput() {
        let snapshot = machine.snapshot
        switch Int.random(in: 0..<6, using: &rng) {
        case 0: feed([.capReached])
        case 1: feed([.pauseExpired])
        case 2: feed([.sleep])
        case 3: feed([.captureLost])
        case 4: if let id = snapshot.active?.id { feed([.secureFieldDetected(id)]) }
        default: if let id = snapshot.finalizing.first { feed([.settled(id, .inserted(.verified))]) }
        }
    }

    private func toggleKey() {
        let bits = Self.flags(for: variant.key)
        let code = Self.keyCode(for: variant.key)
        if physical.rawValue & bits.rawValue == bits.rawValue {
            physical = CGEventFlags(rawValue: physical.rawValue & ~bits.rawValue)
            deliverUnlessDropped(.flags(keyCode: code, flags: physical, machTime: tick))
        } else {
            let before = physical
            physical = CGEventFlags(rawValue: physical.rawValue | bits.rawValue)
            deliver(.flags(keyCode: code, flags: physical, machTime: tick), flagsBefore: before)
        }
    }

    private func toggleChord() {
        let control = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
        let option = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
        if physical.contains(.maskControl) {
            physical = CGEventFlags(rawValue: physical.rawValue & ~option.rawValue)
            deliverUnlessDropped(.flags(keyCode: CGKeyCode(kVK_Option), flags: physical, machTime: tick))
            physical = CGEventFlags(rawValue: physical.rawValue & ~control.rawValue)
            deliverUnlessDropped(.flags(keyCode: CGKeyCode(kVK_Control), flags: physical, machTime: tick))
        } else {
            var before = physical
            physical = CGEventFlags(rawValue: physical.rawValue | control.rawValue)
            deliver(.flags(keyCode: CGKeyCode(kVK_Control), flags: physical, machTime: tick), flagsBefore: before)
            before = physical
            physical = CGEventFlags(rawValue: physical.rawValue | option.rawValue)
            deliver(.flags(keyCode: CGKeyCode(kVK_Option), flags: physical, machTime: tick), flagsBefore: before)
        }
    }

    private func deliverUnlessDropped(_ event: KeyEvent) {
        if dropKeyUps && Int.random(in: 0..<4, using: &rng) == 0 { return }
        deliver(event, flagsBefore: nil)
    }

    /// Like the controller: reconcile against the state before this event (inside the tap
    /// callback `flagsState` lags by the current event, D3), then map the event.
    private func deliver(_ event: KeyEvent, flagsBefore: CGEventFlags? = nil) {
        let before: CGEventFlags
        if let flagsBefore {
            before = flagsBefore
        } else if case .flags(let code, _, _) = event {
            // A release: before it, the released key was still down.
            before = CGEventFlags(rawValue: physical.rawValue | Self.releasedBits(code).rawValue)
        } else {
            before = physical
        }
        feed(mapper.reconcile(flags: before, at: tick))
        checkAfterReconcile(self, before)
        switch mapper.map(event) {
        case .input(let input): feed([input])
        case .reconcile: feed(mapper.reconcile(flags: physical, at: tick))
        case .none: break
        }
        settle()
    }

    private func feed(_ inputs: [MachineInput]) {
        for input in inputs {
            _ = machine.handle(input, at: now)
            settle()
        }
    }

    private func settle() {
        registrar?.apply(desired)
        check(self)
    }

    private func advance() {
        now += .milliseconds(Int.random(in: 0...700, using: &rng))
        tick += 1
    }

    // MARK: Key facts

    static func flags(for key: DictationKey) -> CGEventFlags {
        switch key {
        case .fn: .maskSecondaryFn
        case .rightOption: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
        case .rightCommand: CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)
        case .controlOption: [.maskControl, .maskAlternate]
        }
    }

    static func keyCode(for key: DictationKey) -> CGKeyCode {
        switch key {
        case .fn: CGKeyCode(kVK_Function)
        case .rightOption: CGKeyCode(kVK_RightOption)
        case .rightCommand: CGKeyCode(kVK_RightCommand)
        case .controlOption: CGKeyCode(kVK_Control)
        }
    }

    private static func releasedBits(_ code: CGKeyCode) -> CGEventFlags {
        switch Int(code) {
        case kVK_Function: .maskSecondaryFn
        case kVK_RightOption: flags(for: .rightOption)
        case kVK_RightCommand: flags(for: .rightCommand)
        case kVK_Option: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
        case kVK_Control: CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
        default: []
        }
    }
}
