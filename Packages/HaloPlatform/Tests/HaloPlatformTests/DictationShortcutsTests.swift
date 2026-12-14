import AppKit
import Carbon.HIToolbox
import HaloPlatform
import Testing

/// Plain values only: no test touches a `KeyboardShortcuts.Name`, a recorder bound to one or
/// `UserDefaults.standard` (D4).
@MainActor
struct DictationShortcutsTests {
    private static let controlCommandV = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(controlKey | cmdKey))
    private static let controlCommandC = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(controlKey | cmdKey))
    private static let controlOptionD = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_D), carbonModifiers: UInt32(controlKey | optionKey))

    private let others: [ShortcutAction: SessionHotkey] = [
        .pasteLastTranscript: controlCommandV, .copyLastTranscript: controlCommandC,
    ]

    @Test func duplicateIsRefusedWithTheExactCopy() {
        #expect(
            DictationShortcuts.refusal(for: Self.controlCommandV, action: .toggleDictation, others: others)
                == "Halo already uses this shortcut for Paste last transcript.")
        #expect(
            DictationShortcuts.refusal(for: Self.controlCommandC, action: .pauseDictation, others: others)
                == "Halo already uses this shortcut for Copy last transcript.")
    }

    @Test func defaultsAreTheGlobalChords() {
        let controlShiftSpace = SessionHotkey(
            keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | shiftKey))
        let optionCommandR = SessionHotkey(keyCode: UInt32(kVK_ANSI_R), carbonModifiers: UInt32(optionKey | cmdKey))
        #expect(
            DictationShortcuts.defaultChords == [
                .pauseDictation: controlShiftSpace, .pasteLastTranscript: Self.controlCommandV,
                .copyLastTranscript: Self.controlCommandC, .recordMeeting: optionCommandR,
            ])
        #expect(DictationShortcuts.defaultChords[.toggleDictation] == nil)
        #expect(DictationShortcuts.defaultChords[.teachHalo] == nil)
    }

    @Test func inAppChordIsRefusedWithItsMeaning() {
        let commandK = SessionHotkey(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey))
        #expect(
            DictationShortcuts.refusal(
                for: commandK, action: .toggleDictation, others: others, inApp: [commandK: "Command Palette"])
                == "Halo uses this shortcut for Command Palette.")
        #expect(DictationShortcuts.refusal(for: commandK, action: .toggleDictation, others: others) == nil)
        // Another dictation action's refusal wins and keeps its copy.
        #expect(
            DictationShortcuts.refusal(
                for: Self.controlCommandV, action: .toggleDictation, others: others,
                inApp: [Self.controlCommandV: "Something"])
                == "Halo already uses this shortcut for Paste last transcript.")
    }

    @Test func freeChordIsAccepted() {
        #expect(DictationShortcuts.refusal(for: Self.controlOptionD, action: .toggleDictation, others: others) == nil)
    }

    @Test func theActionsOwnChordIsNotADuplicate() {
        #expect(
            DictationShortcuts.refusal(
                for: Self.controlCommandV, action: .pasteLastTranscript,
                others: [.pasteLastTranscript: Self.controlCommandV]) == nil)
    }

    @Test func applySetsTheMenuItemKeyEquivalent() {
        let item = NSMenuItem(title: "Paste Last Transcript", action: nil, keyEquivalent: "")
        DictationShortcuts.apply(MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]), to: item)
        #expect(item.keyEquivalent == "v")
        #expect(item.keyEquivalentModifierMask == [.control, .command])
        DictationShortcuts.apply(nil, to: item)
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    @Test func fixedLookupReturnsItsValues() {
        let key = MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command])
        let lookup = ShortcutLookup.fixed(
            menuKeys: [.copyLastTranscript: key], chords: [.copyLastTranscript: Self.controlCommandC])
        #expect(lookup.menuKey(.copyLastTranscript) == key)
        #expect(lookup.chord(.copyLastTranscript) == Self.controlCommandC)
        #expect(lookup.menuKey(.toggleDictation) == nil)
    }

    @Test(arguments: [
        // (takenBySystem, heldBySession, probeRefused, expected)
        (true, false, false, ShortcutConflict.system),
        (true, false, true, .system),
        (true, true, false, .system),
        (true, true, true, .system),
    ])
    func systemShortcutWins(_ c: (Bool, Bool, Bool, ShortcutConflict)) {
        #expect(ShortcutConflict.decide(takenBySystem: c.0, heldBySession: c.1, probeRefused: c.2) == c.3)
    }

    @Test func heldBySessionGivesNil() {
        #expect(ShortcutConflict.decide(takenBySystem: false, heldBySession: true, probeRefused: true) == nil)
        #expect(ShortcutConflict.decide(takenBySystem: false, heldBySession: true, probeRefused: false) == nil)
    }

    @Test func probeRefusedGivesOtherApp() {
        #expect(ShortcutConflict.decide(takenBySystem: false, heldBySession: false, probeRefused: true) == .otherApp)
    }

    @Test func probeAcceptedGivesNil() {
        #expect(ShortcutConflict.decide(takenBySystem: false, heldBySession: false, probeRefused: false) == nil)
    }

    @Test func conflictCodes() {
        #expect(ShortcutConflict.system.rawValue == "system")
        #expect(ShortcutConflict.otherApp.rawValue == "otherApp")
    }

    @Test func actionTitles() {
        let titles = [
            "Toggle dictation", "Pause or resume", "Paste last transcript", "Copy last transcript", "Record meeting",
            "Teach Halo the selected word",
        ]
        #expect(ShortcutAction.allCases.map(\.title) == titles)
    }

    private static let optionCommandR = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_R), carbonModifiers: UInt32(optionKey | cmdKey))

    @Test func recordMeetingDefaultsToOptionCommandR() {
        #expect(DictationShortcuts.recordMeetingDefault == Self.optionCommandR)
    }

    @Test func optionCommandRIsRefusedForAnotherAction() {
        let others: [ShortcutAction: SessionHotkey] = [.recordMeeting: DictationShortcuts.recordMeetingDefault]
        #expect(
            DictationShortcuts.refusal(for: Self.optionCommandR, action: .toggleDictation, others: others)
                == "Halo already uses this shortcut for Record meeting.")
        #expect(
            DictationShortcuts.refusal(
                for: Self.optionCommandR, action: .recordMeeting, others: [.recordMeeting: Self.optionCommandR]) == nil)
    }
}
