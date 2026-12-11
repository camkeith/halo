import AppKit
import Carbon.HIToolbox
import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The Shortcuts step's practice and demonstration (add-onboarding-shortcuts D5, D6, task 6.2): key events through
/// the real `KeyMapper` and `DictationMachine` on a `TestClock`, the rehearsal bar, practiced rows, emphasis, chord
/// matching against a fixed `ShortcutLookup`, and the demo script. No microphone, speech service, store or pasteboard
/// write: `ShortcutPractice` takes none of them.
@Suite @MainActor struct ShortcutPracticeTests {
    private struct Harness {
        let practice: ShortcutPractice
        let clock: TestClock
        let settings: DictationSettings
    }

    private static let ctrlOptionP = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_P), carbonModifiers: UInt32(controlKey | optionKey))
    private static let ctrlOptionD = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_D), carbonModifiers: UInt32(controlKey | optionKey))

    private static func harness(
        behavior: DictationKeyBehavior = .hold,
        chords: [ShortcutAction: SessionHotkey] = DictationShortcuts.defaultChords,
        reduceMotion: Bool = false, lookup: ShortcutLookup? = nil
    ) -> Harness {
        let suite = "ShortcutPracticeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = DictationSettings(defaults: defaults, globe: { .doNothing })
        settings.keyBehavior = behavior
        let clock = TestClock()
        let practice = ShortcutPractice(
            settings: settings, lookup: lookup ?? .fixed(chords: chords), voiceOver: { false },
            reduceMotion: reduceMotion,
            clock: clock, date: { Date(timeIntervalSinceReferenceDate: 0) })
        return Harness(practice: practice, clock: clock, settings: settings)
    }

    // MARK: Events

    private static func flags(carbon: UInt32) -> UInt64 {
        var flags: CGEventFlags = []
        if carbon & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if carbon & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if carbon & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if carbon & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if carbon & UInt32(kEventKeyModifierFnMask) != 0 { flags.insert(.maskSecondaryFn) }
        return flags.rawValue
    }

    private func fn(_ down: Bool, _ h: Harness) {
        let flags = down ? CGEventFlags.maskSecondaryFn.rawValue : 0
        let read = PracticeKeyReader(
            type: .flagsChanged, keyCode: UInt16(kVK_Function), flags: flags, carbonModifiers: 0)
        #expect(read.map(h.practice.handle) == false)
    }

    /// A key-down and its key-up; returns whether the key-down was consumed.
    @discardableResult
    private func press(_ hotkey: SessionHotkey, _ h: Harness, release: Bool = true) -> Bool {
        let flags = Self.flags(carbon: hotkey.carbonModifiers)
        let down = PracticeKeyReader(
            type: .keyDown, keyCode: UInt16(hotkey.keyCode), flags: flags, carbonModifiers: hotkey.carbonModifiers)
        let consumed = down.map(h.practice.handle) ?? false
        if release {
            let up = PracticeKeyReader(
                type: .keyUp, keyCode: UInt16(hotkey.keyCode), flags: flags, carbonModifiers: hotkey.carbonModifiers)
            _ = up.map(h.practice.handle)
        }
        return consumed
    }

    private func lock(_ h: Harness) {
        fn(true, h)
        h.clock.advance(by: .milliseconds(100))
        fn(false, h)
        h.clock.advance(by: .milliseconds(200))
        fn(true, h)
        h.clock.advance(by: .milliseconds(100))
        fn(false, h)
    }

    // MARK: Hold and tap

    @Test func aShortTapDoesNotCountAsAHold() {
        let h = Self.harness()
        fn(true, h)
        #expect(h.practice.bar.kind == .listening(labeled: false))
        h.clock.advance(by: .milliseconds(120))
        fn(false, h)
        #expect(h.practice.bar.kind == .hidden)
        #expect(!h.practice.practiced.contains("hold"))
    }

    @Test func aHoldWritesThenReadyThenHides() async {
        let h = Self.harness()
        fn(true, h)
        #expect(h.practice.keysDown == [.fn])
        #expect(h.practice.chordsDown.contains("hold"))
        h.clock.advance(by: .milliseconds(800))
        fn(false, h)
        #expect(h.practice.bar.kind == .writing(labeled: false))
        #expect(h.practice.bar.showStreak)
        #expect(h.practice.practiced == ["hold"])
        #expect(h.practice.keysDown.isEmpty)
        #expect(await eventually { h.clock.sleepers == 1 })
        h.clock.advance(by: ShortcutPractice.writing)
        #expect(await eventually { h.practice.bar.kind == .ready(labeled: false) })
        #expect(await eventually { h.clock.sleepers == 1 })
        h.clock.advance(by: ShortcutPractice.ready)
        #expect(await eventually { h.practice.bar.kind == .hidden })
    }

    @Test func theLevelRisesAboveTheFloorWithin100Milliseconds() {
        let h = Self.harness()
        #expect(h.practice.level() == FloatingBarMotion.stoppedLevelDBFS)
        fn(true, h)
        h.clock.advance(by: .milliseconds(50))
        let level = h.practice.level()
        #expect(level > FloatingBarMotion.loudnessFloorDBFS)
        #expect(FloatingBarReducer.fillFraction(level) > 0)
        h.clock.advance(by: .milliseconds(1_000))
        #expect((-30.0...(-18.0)).contains(h.practice.level()))
    }

    @Test func aDoubleTapLocksHandsFree() {
        let h = Self.harness()
        fn(true, h)
        h.clock.advance(by: .milliseconds(100))
        fn(false, h)
        h.clock.advance(by: .milliseconds(200))
        fn(true, h)
        #expect(h.practice.bar.kind == .listening(labeled: true))
        h.clock.advance(by: .milliseconds(100))
        fn(false, h)
        #expect(h.practice.bar.kind == .listening(labeled: true))
        #expect(h.practice.practiced == ["lock"])
    }

    @Test func fnSpaceLocksHandsFree() {
        let h = Self.harness()
        fn(true, h)
        h.clock.advance(by: .milliseconds(100))
        #expect(press(.fnSpace, h))
        #expect(h.practice.bar.kind == .listening(labeled: true))
        #expect(h.practice.practiced.contains("lock"))
        fn(false, h)
        #expect(h.practice.bar.kind == .listening(labeled: true))
    }

    @Test func tapBehaviorStartsAndStopsWithTaps() async {
        let h = Self.harness(behavior: .tap)
        fn(true, h)
        h.clock.advance(by: .milliseconds(100))
        fn(false, h)
        #expect(h.practice.bar.kind == .listening(labeled: true))
        h.clock.advance(by: .milliseconds(1_000))
        fn(true, h)
        #expect(h.practice.bar.kind == .writing(labeled: true))
        fn(false, h)
        #expect(h.practice.practiced == ["hold"])
    }

    @Test func aRecordedToggleStartsAndStops() {
        var chords = DictationShortcuts.defaultChords
        chords[.toggleDictation] = Self.ctrlOptionD
        let h = Self.harness(chords: chords)
        #expect(press(Self.ctrlOptionD, h))
        #expect(h.practice.bar.kind == .listening(labeled: true))
        h.clock.advance(by: .milliseconds(500))
        #expect(press(Self.ctrlOptionD, h))
        #expect(h.practice.bar.kind == .writing(labeled: true))
        #expect(!h.practice.practiced.contains("lock"))
    }

    // MARK: Pause and cancel

    @Test func pauseWhileLockedPausesAndResumes() {
        let h = Self.harness()
        lock(h)
        let pause = DictationShortcuts.defaultChords[.pauseDictation]!
        #expect(press(pause, h))
        #expect(h.practice.bar.kind == .paused(labeled: true))
        #expect(h.practice.practiced.contains("pauseDictation"))
        let frozen = h.practice.level()
        h.clock.advance(by: .milliseconds(300))
        #expect(h.practice.level() == frozen)
        #expect(press(pause, h))
        #expect(h.practice.bar.kind == .listening(labeled: true))
    }

    @Test func pauseWithNoSessionLightsAndEmphasizesWithoutPracticing() async {
        let h = Self.harness()
        let pause = DictationShortcuts.defaultChords[.pauseDictation]!
        #expect(press(pause, h, release: false))
        #expect(h.practice.chordsDown == ["pauseDictation"])
        #expect(h.practice.emphasized == ["pauseDictation"])
        #expect(h.practice.practiced.isEmpty)
        #expect(h.practice.bar.kind == .hidden)
        let up = PracticeKeyReader(
            type: .keyUp, keyCode: UInt16(pause.keyCode), flags: 0, carbonModifiers: pause.carbonModifiers)
        _ = up.map(h.practice.handle)
        #expect(h.practice.chordsDown.isEmpty)
        #expect(await eventually { h.clock.sleepers == 1 })
        h.clock.advance(by: ShortcutPractice.emphasis)
        #expect(await eventually { h.practice.emphasized.isEmpty })
    }

    @Test func escCancelsAPracticeSession() {
        let h = Self.harness()
        fn(true, h)
        h.clock.advance(by: .milliseconds(100))
        #expect(press(.escape, h))
        #expect(h.practice.bar.kind == .hidden)
        #expect(h.practice.practiced == ["cancel"])
    }

    @Test func escWithNoSessionEmphasizesOnly() {
        let h = Self.harness()
        #expect(press(.escape, h))
        #expect(h.practice.emphasized == ["cancel"])
        #expect(h.practice.practiced.isEmpty)
    }

    // MARK: Recorded chords

    @Test func aRecordedPauseChordPausesALockedSessionAfterReload() {
        let h = Self.harness()
        var chords = DictationShortcuts.defaultChords
        chords[.pauseDictation] = Self.ctrlOptionP
        h.practice.reload(lookup: .fixed(chords: chords), settings: h.settings)
        lock(h)
        #expect(press(Self.ctrlOptionP, h))
        #expect(h.practice.bar.kind == .paused(labeled: true))
        #expect(h.practice.practiced.contains("pauseDictation"))
        // The old chord no longer matches and passes through.
        #expect(!press(DictationShortcuts.defaultChords[.pauseDictation]!, h))
    }

    @Test func aChordChangeClearsThatRowsPracticedMark() {
        let h = Self.harness()
        #expect(press(DictationShortcuts.defaultChords[.pasteLastTranscript]!, h))
        #expect(press(DictationShortcuts.defaultChords[.copyLastTranscript]!, h))
        #expect(h.practice.practiced == ["pasteLastTranscript", "copyLastTranscript"])
        var chords = DictationShortcuts.defaultChords
        chords[.pasteLastTranscript] = SessionHotkey(
            keyCode: UInt32(kVK_ANSI_B), carbonModifiers: UInt32(controlKey | cmdKey))
        h.practice.reload(lookup: .fixed(chords: chords), settings: h.settings)
        #expect(h.practice.practiced == ["copyLastTranscript"])
    }

    @Test func changingTheBackingStoreOfTheSameLookupClearsOnlyTheChangedRow() {
        @MainActor final class Store { var chords = DictationShortcuts.defaultChords }
        let store = Store()
        let lookup = ShortcutLookup(menuKey: { _ in nil }, chord: { store.chords[$0] })
        let h = Self.harness(lookup: lookup)
        #expect(press(store.chords[.pasteLastTranscript]!, h))
        #expect(press(store.chords[.copyLastTranscript]!, h))
        store.chords.removeValue(forKey: .pasteLastTranscript)
        h.practice.reload(lookup: lookup, settings: h.settings)
        #expect(h.practice.practiced == ["copyLastTranscript"])
    }

    @Test func replayOwnsTheBarWhileThePreviousPracticeWouldFinish() async {
        let h = Self.harness()
        fn(true, h)
        h.clock.advance(by: .milliseconds(800))
        fn(false, h)
        #expect(await eventually { h.clock.sleepers == 1 })
        h.practice.playDemo()
        #expect(await eventually { h.practice.demo == .holdDown })
        h.clock.advance(by: ShortcutPractice.writing)
        for _ in 0..<50 { await Task.yield() }
        #expect(h.practice.bar.kind == .listening(labeled: false))
        #expect(h.practice.practiced.contains("hold"))
    }

    @Test func stoppingReplayBeforeItsFirstTurnKeepsTheBarHidden() async {
        let h = Self.harness()
        h.practice.playDemo()
        h.practice.stop()
        for _ in 0..<50 { await Task.yield() }
        #expect(h.practice.demo == nil)
        #expect(h.practice.bar.kind == .hidden)
    }

    @Test func aKeyChangeClearsTheHoldAndLockRows() {
        let h = Self.harness()
        lock(h)
        #expect(h.practice.practiced == ["lock"])
        h.settings.key = .rightOption
        h.practice.reload(lookup: .fixed(chords: DictationShortcuts.defaultChords), settings: h.settings)
        #expect(h.practice.practiced.isEmpty)
        #expect(h.practice.bar.kind == .hidden)
        // Fn no longer starts a session; Right Option does.
        fn(true, h)
        #expect(h.practice.bar.kind == .hidden)
        #expect(h.practice.keysDown == [.fn])
    }

    // MARK: No side effects

    /// Practice touches no clipboard: the pasteboard's change count is read (never its contents) before and after.
    @Test func pasteAndCopyLastTouchNothing() {
        let h = Self.harness()
        let changeCount = NSPasteboard.general.changeCount
        #expect(press(DictationShortcuts.defaultChords[.copyLastTranscript]!, h))
        #expect(press(DictationShortcuts.defaultChords[.pasteLastTranscript]!, h))
        lock(h)
        #expect(h.practice.practiced == ["copyLastTranscript", "pasteLastTranscript", "lock"])
        #expect(NSPasteboard.general.changeCount == changeCount)
    }

    @Test func otherKeysPassThrough() {
        let h = Self.harness()
        #expect(!press(SessionHotkey(keyCode: UInt32(kVK_ANSI_A)), h))
        #expect(!press(SessionHotkey(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(cmdKey)), h))
        #expect(h.practice.practiced.isEmpty)
    }

    // MARK: Demonstration (D6)

    @Test func everyDemoPhaseFadesUnderReduceMotion() {
        for behavior in DictationKeyBehavior.allCases {
            let still = ShortcutsDemo.script(behavior: behavior, reduceMotion: true)
            #expect(!still.isEmpty)
            #expect(still.allSatisfy { $0.transition == .fade })
            let moving = ShortcutsDemo.script(behavior: behavior, reduceMotion: false)
            #expect(moving.allSatisfy { $0.transition == .motion })
        }
        #expect(ShortcutsDemo.script(behavior: .hold, reduceMotion: false).map(\.phase) == ShortcutsDemoPhase.allCases)
        #expect(
            ShortcutsDemo.script(behavior: .tap, reduceMotion: false).map(\.phase) == [
                .firstTap, .locked, .stopTap, .lockWriting, .lockReady,
            ])
    }

    @Test func theDemoPlaysOnceThroughEveryPhaseThenReplays() async {
        let h = Self.harness()
        h.practice.playDemo()
        for phase in ShortcutsDemoPhase.allCases {
            #expect(await eventually { h.practice.demo == phase && h.clock.sleepers == 1 })
            #expect(h.practice.bar.kind == phase.barKind)
            if case .listening = phase.barKind {
                h.clock.advance(by: .milliseconds(50))
                #expect(h.practice.level() > FloatingBarMotion.loudnessFloorDBFS)
                h.clock.advance(by: .seconds(phase.duration) - .milliseconds(50))
            } else {
                h.clock.advance(by: .seconds(phase.duration))
            }
        }
        #expect(await eventually { h.practice.demo == nil })
        #expect(h.practice.bar.kind == .hidden)

        h.practice.playDemo()
        #expect(await eventually { h.practice.demo == .holdDown })
    }

    @Test func reduceMotionDemoWritesWithoutTheStreak() async {
        let h = Self.harness(reduceMotion: true)
        h.practice.playDemo()
        #expect(await eventually { h.practice.demo == .holdDown && h.clock.sleepers == 1 })
        h.clock.advance(by: .seconds(ShortcutsDemoPhase.holdDown.duration))
        #expect(await eventually { h.practice.demo == .holdWriting })
        #expect(h.practice.bar.kind == .writing(labeled: false))
        #expect(!h.practice.bar.showStreak)
        #expect(h.practice.bar.reduceMotion)
    }

    @Test func aPracticeKeyStopsTheDemo() async {
        let h = Self.harness()
        h.practice.playDemo()
        #expect(await eventually { h.practice.demo == .holdDown })
        h.clock.advance(by: .milliseconds(200))
        // A bare modifier that is no dictation key leaves the demo playing.
        let shift = PracticeKeyReader(
            type: .flagsChanged, keyCode: UInt16(kVK_Shift), flags: CGEventFlags.maskShift.rawValue,
            carbonModifiers: UInt32(shiftKey))
        _ = shift.map(h.practice.handle)
        #expect(h.practice.demo == .holdDown)
        fn(true, h)
        #expect(h.practice.demo == nil)
        #expect(h.practice.bar.kind == .listening(labeled: false))
        h.clock.advance(by: .milliseconds(50))
        #expect(h.practice.level() > FloatingBarMotion.loudnessFloorDBFS)
    }
}
