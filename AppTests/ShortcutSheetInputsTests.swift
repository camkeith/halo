import AppKit
import Carbon.HIToolbox
import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The shortcut sheet built from fixed settings and a fixed `ShortcutLookup` (add-onboarding-shortcuts D10, task
/// 6.0). No test reads the real defaults or KeyboardShortcuts.
@Suite @MainActor struct ShortcutSheetInputsTests {
    private static let pause = MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift])
    private static let paste = MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command])
    private static let copy = MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command])
    private static let defaults: [ShortcutAction: MenuKeyEquivalent] = [
        .pauseDictation: pause, .pasteLastTranscript: paste, .copyLastTranscript: copy,
    ]

    private static func settings(globe: GlobeKeyAction = .doNothing) -> DictationSettings {
        let suite = "ShortcutSheetInputsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return DictationSettings(defaults: defaults, globe: { globe })
    }

    private static func sheet(
        _ settings: DictationSettings, globeActs: Bool = false,
        menuKeys: [ShortcutAction: MenuKeyEquivalent] = defaults,
        chords: [ShortcutAction: SessionHotkey] = [:], voiceOverRunning: Bool = false
    ) -> ShortcutSheet {
        ShortcutSheetInputs.make(
            settings: settings, globeActs: globeActs, lookup: .fixed(menuKeys: menuKeys, chords: chords),
            registry: .shipping, voiceOverRunning: voiceOverRunning)
    }

    private static func row(_ sheet: ShortcutSheet, _ id: String) -> ShortcutSheet.Row? {
        sheet.dictation.first { $0.id == id }
    }

    private static func labels(_ caps: [[KeyCap]]) -> [[String]] { caps.map { $0.map(\.label) } }

    @Test func defaultsListEveryCoreShortcut() {
        let sheet = Self.sheet(Self.settings())
        #expect(
            sheet.dictation.map(\.id) == [
                "hold", "lock", "command", "pauseDictation", "cancel", "pasteLastTranscript", "copyLastTranscript",
            ])
        #expect(Self.labels(Self.row(sheet, "hold")?.caps ?? []) == [["fn"]])
        #expect(Self.labels(Self.row(sheet, "lock")?.caps ?? []) == [["fn", "×2"], ["fn", "space"]])
        #expect(Self.labels(Self.row(sheet, "pauseDictation")?.caps ?? []) == [["control", "shift", "space"]])
        #expect(Self.labels(Self.row(sheet, "cancel")?.caps ?? []) == [["esc"]])
        #expect(Self.labels(Self.row(sheet, "pasteLastTranscript")?.caps ?? []) == [["control", "command", "V"]])
        #expect(Self.labels(Self.row(sheet, "copyLastTranscript")?.caps ?? []) == [["control", "command", "C"]])
        #expect(Self.row(sheet, "toggleDictation") == nil)
        #expect(sheet.menuSubtitle == "Hold Fn\ndouble-tap to lock")

        let bound = LibraryShortcuts.table(registry: .shipping).filter { $0.status == .bound && $0.scope == .menu }
        var meanings: [String] = []
        for row in bound where !meanings.contains(row.meaning) { meanings.append(row.meaning) }
        #expect(sheet.window.map(\.label) == meanings)
        #expect(Set(sheet.window.map(\.id)).count == sheet.window.count)
        #expect(!sheet.window.isEmpty)
    }

    @Test func aRecordedToggleFollowsTheLockRow() {
        var keys = Self.defaults
        keys[.toggleDictation] = MenuKeyEquivalent(keyEquivalent: "d", modifierMask: [.control, .option])
        let sheet = Self.sheet(Self.settings(), menuKeys: keys)
        #expect(Array(sheet.dictation.map(\.id).prefix(4)) == ["hold", "lock", "command", "toggleDictation"])
        #expect(Self.labels(Self.row(sheet, "toggleDictation")?.caps ?? []) == [["control", "option", "D"]])
    }

    @Test func aClearedCopyLastReadsNotSet() {
        var keys = Self.defaults
        keys[.copyLastTranscript] = nil
        let row = Self.row(Self.sheet(Self.settings(), menuKeys: keys), "copyLastTranscript")
        #expect(row?.notSet == true)
        #expect(row?.caps.isEmpty == true)
    }

    /// The row goes with the setting, and with VoiceOver where it has the keys (add-voice-commands D13).
    @Test func theCommandRowFollowsTheSettingAndVoiceOver() {
        let settings = Self.settings()
        #expect(Self.labels(Self.row(Self.sheet(settings), "command")?.caps ?? []) == [["fn", "control"]])
        #expect(Self.row(Self.sheet(settings, voiceOverRunning: true), "command") != nil)
        settings.commands = false
        #expect(Self.row(Self.sheet(settings), "command") == nil)
        settings.commands = true
        for key in [DictationKey.rightOption, .controlOption] {
            settings.key = key
            #expect(Self.row(Self.sheet(settings), "command") != nil)
            #expect(Self.row(Self.sheet(settings, voiceOverRunning: true), "command") == nil)
        }
    }

    /// Dvorak: the key at the ANSI V position types "k", and the menu shows K; the caps follow the menu.
    @Test func capsShowTheMenuKeyCharacterNotTheKeyCodesLetter() {
        var keys = Self.defaults
        keys[.pasteLastTranscript] = MenuKeyEquivalent(keyEquivalent: "k", modifierMask: [.control, .command])
        let chords: [ShortcutAction: SessionHotkey] = [
            .pasteLastTranscript: SessionHotkey(
                keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(controlKey | cmdKey))
        ]
        let row = Self.row(Self.sheet(Self.settings(), menuKeys: keys, chords: chords), "pasteLastTranscript")
        #expect(Self.labels(row?.caps ?? []) == [["control", "command", "K"]])
    }

    /// Fn with the Globe key acting and the fallback on: every row names Control and Option (D20).
    @Test func fnWithTheGlobeActingNamesControlAndOption() {
        let settings = Self.settings(globe: .emojiAndSymbols)
        #expect(settings.key == .fn)
        #expect(settings.controlOption)
        let sheet = Self.sheet(settings, globeActs: true)
        #expect(Self.labels(Self.row(sheet, "hold")?.caps ?? []) == [["control", "option"]])
        #expect(Self.labels(Self.row(sheet, "lock")?.caps ?? []) == [["control", "option", "×2"]])
        #expect(sheet.menuSubtitle == "Hold Control and Option\ndouble-tap to lock")
    }

    @Test(arguments: [DictationKeyBehavior.hold, .tap])
    func voiceOverAnnotatesConfiguredCapsAndRestoresInstructions(_ behavior: DictationKeyBehavior) {
        let settings = Self.settings()
        settings.key = .controlOption
        settings.keyBehavior = behavior
        let ordinary = Self.sheet(settings)
        let blocked = Self.sheet(settings, voiceOverRunning: true)
        for id in ["hold", "lock"] {
            #expect(Self.row(blocked, id)?.caps == Self.row(ordinary, id)?.caps)
        }
        #expect(Self.row(blocked, "hold")?.condition == "VoiceOver uses these keys")
        #expect((Self.row(blocked, "lock")?.condition != nil) == (behavior == .hold))
        #expect(blocked.menuSubtitle == "VoiceOver uses\nControl and Option")
        #expect(Self.sheet(settings) == ordinary)
        #expect(settings.key == .controlOption)
    }

    @Test func voiceOverLeavesFnAvailableWhenGlobeActs() {
        let settings = Self.settings(globe: .emojiAndSymbols)
        let sheet = Self.sheet(settings, globeActs: true, voiceOverRunning: true)
        #expect(Self.labels(Self.row(sheet, "hold")?.caps ?? []) == [["fn"]])
        #expect(Self.row(sheet, "hold")?.condition == nil)
        #expect(sheet.menuSubtitle == "Hold Fn\ndouble-tap to lock")
    }

    @Test func tapBehaviorWithRightCommand() {
        let settings = Self.settings()
        settings.key = .rightCommand
        settings.keyBehavior = .tap
        let sheet = Self.sheet(settings)
        #expect(Self.row(sheet, "hold")?.label == "Tap to start and stop")
        #expect(Self.labels(Self.row(sheet, "hold")?.caps ?? []) == [["right command"]])
        #expect(Self.row(sheet, "lock") == nil)
        #expect(sheet.menuSubtitle == "Tap Right Command\nto start and stop")
    }

    /// While VoiceOver runs it takes every chord with both Control and Option, so those window rows say to use the
    /// menu (add-notes-live-editing D15); otherwise no row carries the line.
    @Test func voiceOverChordsSayToUseTheMenu() {
        let settings = Self.settings()
        let quiet = Self.sheet(settings)
        #expect(!quiet.window.contains { $0.condition == ShortcutSheet.voiceOverChord })
        let running = Self.sheet(settings, voiceOverRunning: true)
        let marked = running.window.filter { $0.condition == ShortcutSheet.voiceOverChord }.map(\.label)
        #expect(Set(marked) == ["Body Text", "Heading 1", "Heading 2", "Heading 3"])
        let others = running.window.filter { $0.condition != ShortcutSheet.voiceOverChord }
        #expect(others.contains { $0.label == "Bulleted List" })
        #expect(
            ShortcutSheet.voiceOverChord == "VoiceOver uses this chord. Use the menu instead.")
    }
}
