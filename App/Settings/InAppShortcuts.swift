import Carbon.HIToolbox
import HaloPlatform
import HaloUI

/// The menu chords Halo binds or reserves, as the dictation shortcut recorder compares them (add-library-views D14).
/// A global hotkey on one of these chords would take it from Halo's own menu, so the recorder refuses it with
/// "Halo uses this shortcut for <meaning>."
enum InAppShortcuts {
    /// The recorder for one dictation action, refusing Halo's in-app chords.
    static func recorder(_ action: ShortcutAction, onChange: (@MainActor () -> Void)? = nil) -> ShortcutRecorder {
        ShortcutRecorder(action, inApp: chords(), onChange: onChange)
    }

    /// `LibraryShortcuts`' bound and reserved menu chords as physical keys with Carbon modifiers.
    static func chords(registry: LibrarySectionRegistry = .shipping) -> [SessionHotkey: String] {
        var chords: [SessionHotkey: String] = [:]
        for (chord, meaning) in LibraryShortcuts.inAppChords(registry: registry) {
            guard let hotkey = hotkey(chord) else { continue }
            chords[hotkey] = meaning
        }
        return chords
    }

    /// The physical key (ANSI layout) and Carbon modifiers of a menu chord, or nil for a key the table lacks.
    static func hotkey(_ chord: KeyChord) -> SessionHotkey? {
        guard let code = keyCodes[chord.key] else { return nil }
        var modifiers = 0
        if chord.modifiers.contains(.command) { modifiers |= cmdKey }
        if chord.modifiers.contains(.shift) { modifiers |= shiftKey }
        if chord.modifiers.contains(.option) { modifiers |= optionKey }
        if chord.modifiers.contains(.control) { modifiers |= controlKey }
        return SessionHotkey(keyCode: UInt32(code), carbonModifiers: UInt32(modifiers))
    }

    /// Menu key equivalents to ANSI virtual key codes. "+" is the Equal key, as Command-Plus is typed on it.
    private static let keyCodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
        "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
        "/": kVK_ANSI_Slash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, "-": kVK_ANSI_Minus,
        "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal, "`": kVK_ANSI_Grave, "\\": kVK_ANSI_Backslash,
        KeyChord.deleteKey: kVK_Delete, KeyChord.returnKey: kVK_Return, KeyChord.escape: kVK_Escape,
        KeyChord.space: kVK_Space, KeyChord.upArrow: kVK_UpArrow, KeyChord.downArrow: kVK_DownArrow,
        KeyChord.leftArrow: kVK_LeftArrow, KeyChord.rightArrow: kVK_RightArrow,
    ]
}
