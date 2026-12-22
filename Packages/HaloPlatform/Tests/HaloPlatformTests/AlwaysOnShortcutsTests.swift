import AppKit
import Carbon.HIToolbox
import HaloPlatform
import Testing

/// Always-on's two recorded shortcuts (add-always-on D11, task 5.6). Plain values only: no test touches a
/// `KeyboardShortcuts.Name` or `UserDefaults.standard`, and `withheld` is all that is read of the live shortcuts.
@MainActor
struct AlwaysOnShortcutsTests {
    private static let controlShiftCommandO = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_O), carbonModifiers: UInt32(controlKey | shiftKey | cmdKey))
    private static let controlShiftCommandA = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(controlKey | shiftKey | cmdKey))

    @Test func bothActionsExistWithTheirWords() {
        #expect(ShortcutAction.toggleAlwaysOn.title == "Turn Always-on On or Off")
        #expect(ShortcutAction.pauseAlwaysOn.title == "Pause or Resume Always-on")
        #expect(ShortcutAction.allCases.contains(.toggleAlwaysOn))
        #expect(ShortcutAction.allCases.contains(.pauseAlwaysOn))
    }

    @Test func defaultChordsAreTheD11Pair() {
        #expect(DictationShortcuts.defaultChords[.toggleAlwaysOn] == Self.controlShiftCommandO)
        #expect(DictationShortcuts.defaultChords[.pauseAlwaysOn] == Self.controlShiftCommandA)
    }

    /// Neither chord may collide with another Halo action's default, and neither may use Control-Option, which
    /// VoiceOver reserves (add-onboarding-shortcuts, issue #134).
    @Test func neitherDefaultCollidesNorUsesControlOption() throws {
        let defaults = DictationShortcuts.defaultChords
        for action in [ShortcutAction.toggleAlwaysOn, .pauseAlwaysOn] {
            let chord = try #require(defaults[action])
            var others = defaults
            others[action] = nil
            #expect(DictationShortcuts.refusal(for: chord, action: action, others: others) == nil, "\(action)")
            let controlOption = UInt32(controlKey | optionKey)
            #expect(chord.carbonModifiers & controlOption != controlOption, "\(action) uses Control-Option")
        }
    }

    @Test func anAlwaysOnChordIsRefusedForAnotherAction() {
        #expect(
            DictationShortcuts.refusal(
                for: Self.controlShiftCommandO, action: .toggleDictation,
                others: [.toggleAlwaysOn: Self.controlShiftCommandO])
                == "Halo already uses this shortcut for Turn Always-on On or Off.")
    }

    @Test func bothDispatchToTheAlwaysOnHandler() {
        var calls: [String] = []
        var handlers = ShortcutHandlers()
        handlers.alwaysOn = { calls.append($0.rawValue) }
        handlers.dictation = { _ in calls.append("dictation") }
        handlers.handle(.toggleAlwaysOn)
        handlers.handle(.pauseAlwaysOn)
        #expect(calls == ["toggleAlwaysOn", "pauseAlwaysOn"])
    }

    /// Halo holds both back unless the App says otherwise, so a build that does not offer Always-on never takes
    /// them from another app (D16).
    @Test func theLiveShortcutsWithholdBothByDefault() {
        #expect(DictationShortcuts.live.withheld == [.toggleAlwaysOn, .pauseAlwaysOn])
    }

    /// A build that does not offer Always-on shows neither chord anywhere and leaves both free for another action.
    @Test func withheldActionsReadAsUnrecorded() {
        let menuKeys = [
            ShortcutAction.toggleAlwaysOn: MenuKeyEquivalent(
                keyEquivalent: "o", modifierMask: [.control, .shift, .command]),
            .recordMeeting: MenuKeyEquivalent(keyEquivalent: "r", modifierMask: [.option, .command]),
        ]
        let recorded = ShortcutLookup.fixed(
            menuKeys: menuKeys,
            chords: [
                .toggleAlwaysOn: Self.controlShiftCommandO, .recordMeeting: DictationShortcuts.recordMeetingDefault,
            ])
        let lookup = recorded.withholding(ShortcutAction.alwaysOnActions)
        #expect(lookup.menuKey(.toggleAlwaysOn) == nil)
        #expect(lookup.chord(.toggleAlwaysOn) == nil)
        #expect(lookup.menuKey(.recordMeeting) == menuKeys[.recordMeeting])
        #expect(lookup.chord(.recordMeeting) == DictationShortcuts.recordMeetingDefault)
        #expect(ShortcutAction.alwaysOnActions == [.toggleAlwaysOn, .pauseAlwaysOn])
    }
}
