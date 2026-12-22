import AppKit
import HaloPlatform
import HaloUI

/// Builds the one shortcut sheet (add-onboarding-shortcuts D10) from the stored dictation settings, the Globe state,
/// the recorded shortcuts and the shortcut table. The onboarding step, the Complete summary, the Keyboard Shortcuts
/// window and the menu subtitle all read it, so the keys never disagree.
enum ShortcutSheetInputs {
    /// The actions the sheet names in its own rows; any other action appears only when recorded, by its title.
    private static let named: Set<ShortcutAction> = [
        .toggleDictation, .pauseDictation, .pasteLastTranscript, .copyLastTranscript,
    ]

    /// The sheet for the instructed key (D20). Each chord's caps come from `lookup.menuKey`, the character of the
    /// current keyboard layout as the menu bar menu shows it; `lookup.chord` (positional) is never read here.
    @MainActor
    static func make(
        settings: DictationSettings, globeActs: Bool, lookup: ShortcutLookup, registry: LibrarySectionRegistry,
        voiceOverRunning: Bool = false, quickAskRegistered: Bool = false
    ) -> ShortcutSheet {
        let availableKey =
            voiceOverRunning
            ? settings.availableInstructionKey(voiceOverRunning: true)
            : settings.instructedKey(globeActs: globeActs)
        let key = availableKey ?? settings.key
        // Quick Ask's chord works only once `QuickAskShortcut` registered it (add-ask D12).
        let shown = ShortcutAction.allCases.filter { !named.contains($0) && ($0 != .quickAsk || quickAskRegistered) }
        let others = shown.compactMap { action in
            lookup.menuKey(action).map {
                ShortcutSheet.Recorded(id: action.rawValue, title: action.title, chord: chord($0))
            }
        }
        return ShortcutSheet.make(
            key: DictationSettingsViewState.Key(rawValue: key.rawValue) ?? .fn,
            behavior: DictationSettingsViewState.KeyBehavior(rawValue: settings.keyBehavior.rawValue) ?? .hold,
            keySpace: settings.keySpace,
            toggle: lookup.menuKey(.toggleDictation).map(chord),
            pause: lookup.menuKey(.pauseDictation).map(chord),
            paste: lookup.menuKey(.pasteLastTranscript).map(chord),
            copy: lookup.menuKey(.copyLastTranscript).map(chord),
            others: others,
            windowRows: LibraryShortcuts.table(registry: registry),
            reservedByVoiceOver: availableKey == nil, voiceOverRunning: voiceOverRunning,
            // Right Option and Control together are VoiceOver's own keys.
            commands: settings.commands && !(voiceOverRunning && key == .rightOption))
    }

    /// A menu key equivalent as a `KeyChord`: the key string as is, the modifier flags mapped one to one.
    static func chord(_ key: MenuKeyEquivalent) -> KeyChord {
        var modifiers: KeyChord.Modifiers = []
        if key.modifierMask.contains(.control) { modifiers.insert(.control) }
        if key.modifierMask.contains(.option) { modifiers.insert(.option) }
        if key.modifierMask.contains(.shift) { modifiers.insert(.shift) }
        if key.modifierMask.contains(.command) { modifiers.insert(.command) }
        return KeyChord(key.keyEquivalent, modifiers)
    }
}
