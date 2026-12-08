import AppKit
import Carbon.HIToolbox
import KeyboardShortcuts
import SwiftUI

/// A Halo action the user can record a shortcut for (add-dictation D4).
public enum ShortcutAction: String, Sendable, CaseIterable {
    case toggleDictation, pauseDictation, pasteLastTranscript, copyLastTranscript
    /// Adds the selected word to the dictionary (add-personalization D13).
    case teachHalo
    /// Shows Quick Ask from any app (add-ask D12). Registered by `QuickAskShortcut`, never by `install`.
    case quickAsk

    /// The action's name in Settings and in the duplicate refusal (D14).
    public var title: String {
        switch self {
        case .toggleDictation: "Toggle dictation"
        case .pauseDictation: "Pause or resume"
        case .pasteLastTranscript: "Paste last transcript"
        case .copyLastTranscript: "Copy last transcript"
        case .teachHalo: "Teach Halo the selected word"
        case .quickAsk: "Quick Ask"
        }
    }
}

/// A recorded shortcut as an `NSMenuItem` shows it: the key equivalent and its modifiers.
public struct MenuKeyEquivalent: Sendable, Equatable {
    public var keyEquivalent: String
    public var modifierMask: NSEvent.ModifierFlags

    public init(keyEquivalent: String, modifierMask: NSEvent.ModifierFlags) {
        self.keyEquivalent = keyEquivalent
        self.modifierMask = modifierMask
    }
}

/// The recorded shortcuts as plain values (D4). The live lookup reads KeyboardShortcuts'
/// storage; tests and fixtures pass fixed values, so they never touch `UserDefaults.standard`.
public struct ShortcutLookup: Sendable {
    /// The menu key equivalent of an action's shortcut, or nil when none is recorded.
    public var menuKey: @MainActor @Sendable (ShortcutAction) -> MenuKeyEquivalent?
    /// An action's shortcut as a key and its Carbon modifiers, or nil when none is recorded.
    public var chord: @MainActor @Sendable (ShortcutAction) -> SessionHotkey?

    public init(
        menuKey: @escaping @MainActor @Sendable (ShortcutAction) -> MenuKeyEquivalent?,
        chord: @escaping @MainActor @Sendable (ShortcutAction) -> SessionHotkey?
    ) {
        self.menuKey = menuKey
        self.chord = chord
    }

    /// A lookup over fixed values.
    public static func fixed(
        menuKeys: [ShortcutAction: MenuKeyEquivalent] = [:], chords: [ShortcutAction: SessionHotkey] = [:]
    ) -> ShortcutLookup {
        ShortcutLookup(menuKey: { menuKeys[$0] }, chord: { chords[$0] })
    }
}

public enum DictationShortcuts {
    /// The default chords, from the same values as the `KeyboardShortcuts.Name` initials, so the
    /// library's shortcut table can check its global rows against them (add-library-views D14).
    /// Toggle has no default.
    public static let defaultChords: [ShortcutAction: SessionHotkey] = {
        var chords: [ShortcutAction: SessionHotkey] = [:]
        for action in ShortcutAction.allCases {
            if let shortcut = action.defaultShortcut { chords[action] = SessionHotkey(shortcut) }
        }
        return chords
    }()

    /// The refusal for recording `chord` for `action`, or nil when no other Halo action uses
    /// it (D4, D14). `others` holds the other actions' shortcuts. `inApp` holds the chords
    /// Halo's menus bind or reserve, with their meanings (add-library-views D14).
    public static func refusal(
        for chord: SessionHotkey, action: ShortcutAction, others: [ShortcutAction: SessionHotkey],
        inApp: [SessionHotkey: String] = [:]
    ) -> String? {
        if let taken = ShortcutAction.allCases.first(where: { $0 != action && others[$0] == chord }) {
            return "Halo already uses this shortcut for \(taken.title)."
        }
        return inApp[chord].map { "Halo uses this shortcut for \($0)." }
    }

    /// Shows `key` on `item`, or clears the item's key equivalent when `key` is nil.
    @MainActor
    public static func apply(_ key: MenuKeyEquivalent?, to item: NSMenuItem) {
        item.keyEquivalent = key?.keyEquivalent ?? ""
        item.keyEquivalentModifierMask = key?.modifierMask ?? []
    }

    /// The live shortcuts: the only code that touches the `KeyboardShortcuts` names, which
    /// read and write `UserDefaults.standard` (D4). Never used by a test.
    @MainActor public static let live = LiveShortcuts()
}

/// The `KeyboardShortcuts` side of `DictationShortcuts` (D4).
@MainActor
public final class LiveShortcuts {
    fileprivate init() {}

    /// Installs the always-on handlers for Toggle Dictation, Paste Last and Copy Last, and
    /// keeps the pause name disabled: Halo registers the pause chord itself, only during a
    /// locked session, through `SessionKeyRegistrar`.
    public func install(onPress: @escaping @MainActor (ShortcutAction) -> Void) {
        for action in [ShortcutAction.toggleDictation, .pasteLastTranscript, .copyLastTranscript, .teachHalo] {
            KeyboardShortcuts.onKeyDown(for: action.name) { onPress(action) }
        }
        KeyboardShortcuts.disable(ShortcutAction.pauseDictation.name)
    }

    /// The Quick Ask chord's registration (add-ask D12): its handler is installed only by `QuickAskShortcut`.
    public var quickAskRegistration: QuickAskRegistration {
        QuickAskRegistration(
            register: { onPress in
                KeyboardShortcuts.removeHandler(for: .quickAsk)
                KeyboardShortcuts.onKeyDown(for: .quickAsk) { onPress() }
            },
            unregister: { KeyboardShortcuts.removeHandler(for: .quickAsk) },
            hasShortcut: { KeyboardShortcuts.getShortcut(for: .quickAsk) != nil },
            isEnabled: { KeyboardShortcuts.isEnabled(for: .quickAsk) })
    }

    /// The recorded shortcuts as plain values.
    public var lookup: ShortcutLookup {
        ShortcutLookup(
            menuKey: { action in
                guard let shortcut = KeyboardShortcuts.getShortcut(for: action.name),
                    let key = shortcut.nsMenuItemKeyEquivalent
                else { return nil }
                return MenuKeyEquivalent(keyEquivalent: key, modifierMask: shortcut.modifiers)
            },
            chord: { action in KeyboardShortcuts.getShortcut(for: action.name).map(SessionHotkey.init) })
    }

    /// The other actions' shortcuts, for the duplicate check.
    fileprivate func chords(except action: ShortcutAction) -> [ShortcutAction: SessionHotkey] {
        let lookup = lookup
        var chords: [ShortcutAction: SessionHotkey] = [:]
        for other in ShortcutAction.allCases where other != action {
            chords[other] = lookup.chord(other)
        }
        return chords
    }
}

/// A shortcut recorder for one action: `KeyboardShortcuts.Recorder` with Halo's duplicate
/// check (D4, D14). The app passes it to the settings view as a view builder and never
/// imports `KeyboardShortcuts` itself.
public struct ShortcutRecorder: View {
    private let action: ShortcutAction
    private let inApp: [SessionHotkey: String]
    private let onChange: (@MainActor () -> Void)?

    /// `inApp` holds the chords Halo's menus bind or reserve, refused with their meanings
    /// (add-library-views D14).
    public init(
        _ action: ShortcutAction, inApp: [SessionHotkey: String] = [:], onChange: (@MainActor () -> Void)? = nil
    ) {
        self.action = action
        self.inApp = inApp
        self.onChange = onChange
    }

    public var body: some View {
        KeyboardShortcuts.Recorder(for: action.name) { _ in
            if action == .pauseDictation { KeyboardShortcuts.disable(ShortcutAction.pauseDictation.name) }
            onChange?()
        }
        .shortcutValidation { shortcut in
            let others = DictationShortcuts.live.chords(except: action)
            guard
                let reason = DictationShortcuts.refusal(
                    for: SessionHotkey(shortcut), action: action, others: others, inApp: inApp)
            else { return .allow }
            return .disallow(reason: reason)
        }
        .accessibilityLabel(action.title)
    }
}

extension SessionHotkey {
    fileprivate init(_ shortcut: KeyboardShortcuts.Shortcut) {
        self.init(keyCode: UInt32(shortcut.carbonKeyCode), carbonModifiers: UInt32(shortcut.carbonModifiers))
    }
}

extension ShortcutAction {
    /// The `KeyboardShortcuts` name; touched only by `LiveShortcuts` and `ShortcutRecorder`.
    fileprivate var name: KeyboardShortcuts.Name {
        switch self {
        case .toggleDictation: .toggleDictation
        case .pauseDictation: .pauseDictation
        case .pasteLastTranscript: .pasteLastTranscript
        case .copyLastTranscript: .copyLastTranscript
        case .teachHalo: .teachHalo
        case .quickAsk: .quickAsk
        }
    }
}

extension ShortcutAction {
    /// The one source of the default chords: the names' initials and `defaultChords`.
    fileprivate var defaultShortcut: KeyboardShortcuts.Shortcut? {
        switch self {
        case .toggleDictation, .teachHalo: nil
        // Control-Shift-Space (spike S1: Option-Space is not reliably Halo's to take).
        case .pauseDictation: .init(.space, modifiers: [.control, .shift])
        case .pasteLastTranscript: .init(.v, modifiers: [.control, .command])
        case .copyLastTranscript: .init(.c, modifiers: [.control, .command])
        // Stored as the name's initial so the dictation recorder refuses it; registered only once seen (add-ask D12).
        case .quickAsk: .init(.k, modifiers: [.control, .command])
        }
    }
}

extension KeyboardShortcuts.Name {
    fileprivate static let toggleDictation = Self("toggleDictation")
    fileprivate static let pauseDictation = Self(
        "pauseDictation", initial: ShortcutAction.pauseDictation.defaultShortcut)
    fileprivate static let pasteLastTranscript = Self(
        "pasteLastTranscript", initial: ShortcutAction.pasteLastTranscript.defaultShortcut)
    fileprivate static let copyLastTranscript = Self(
        "copyLastTranscript", initial: ShortcutAction.copyLastTranscript.defaultShortcut)
    fileprivate static let teachHalo = Self("teachHalo")
    fileprivate static let quickAsk = Self("quickAsk", initial: ShortcutAction.quickAsk.defaultShortcut)
}
