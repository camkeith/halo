import AppKit
import Carbon.HIToolbox
import KeyboardShortcuts
import SwiftUI

/// A Halo action the user can record a shortcut for (add-dictation D4; the last four improve-notch-island D20). Open
/// Today opens today's note from any app (add-notes-editor D16); the App handles it, not the dictation controller.
public enum ShortcutAction: String, Sendable, CaseIterable {
    case toggleDictation, pauseDictation, pasteLastTranscript, copyLastTranscript
    /// Starts or stops a meeting from anywhere (add-meeting-capture D18).
    case recordMeeting
    /// Adds the selected word to the dictionary (add-personalization D13).
    case teachHalo
    /// The next of the owner's languages for the app in front (add-writing-styles-and-languages D7). No default chord.
    case switchLanguage
    /// Opens today's note from any app (add-notes-editor D16).
    case openToday
    /// Shows Quick Ask from any app (add-ask D12). Registered by `QuickAskShortcut`, never by `install`.
    case quickAsk

    case showHaloControls, hideWhilePresenting, undoAIEdit, openDictations

    /// Turns Always-on on or off from anywhere (add-always-on D11). Only a person may turn it on (D5), so the app
    /// routes this through `AlwaysOnController.turnOn(from: .shortcut)`.
    case toggleAlwaysOn
    /// Pauses or resumes Always-on (D11). It never turns Always-on on.
    case pauseAlwaysOn

    /// The action's name in Settings and in the duplicate refusal (D14).
    public var title: String {
        switch self {
        case .toggleDictation: "Toggle dictation"
        case .pauseDictation: "Pause or resume"
        case .pasteLastTranscript: "Paste last transcript"
        case .copyLastTranscript: "Copy last transcript"
        case .recordMeeting: "Record meeting"
        case .teachHalo: "Teach Halo the selected word"
        case .switchLanguage: "Switch language"
        case .openToday: "Open Today"
        case .quickAsk: "Quick Ask"
        case .showHaloControls: "Show Halo Controls"
        case .hideWhilePresenting: "Hide While Presenting"
        case .undoAIEdit: "Undo AI Edit"
        case .openDictations: "Open Dictations"
        case .toggleAlwaysOn: "Turn Always-on On or Off"
        case .pauseAlwaysOn: "Pause or Resume Always-on"
        }
    }
}

/// What each recorded shortcut runs (improve-notch-island D20). Each handler does nothing until the App sets it.
@MainActor
public struct ShortcutHandlers {
    /// Dictation shortcuts, Teach Halo and Record Meeting (the controller hands Record Meeting to the meeting
    /// coordinator, add-meeting-capture D18).
    public var dictation: @MainActor (ShortcutAction) -> Void = { _ in }
    /// Opens the notch dial pinned; pressed again, the hub or close (D17).
    public var showHaloControls: @MainActor () -> Void = {}
    /// Turns Hide While Presenting on or off (D8).
    public var hideWhilePresenting: @MainActor () -> Void = {}
    /// Undo or Redo AI Edit on the last dictation (D13).
    public var undoAIEdit: @MainActor () -> Void = {}
    /// Opens Dictations, as the status menu's Open Dictations.
    public var openDictations: @MainActor () -> Void = {}
    /// Opens today's note from any app (add-notes-editor D16).
    public var openToday: @MainActor () -> Void = {}
    /// Turns Always-on on or off, and pauses or resumes it (add-always-on D11). The App routes both through
    /// `AlwaysOnController`, the only code that may start a background recording (D5).
    public var alwaysOn: @MainActor (ShortcutAction) -> Void = { _ in }

    public init() {}

    /// Runs `action`'s handler.
    public func handle(_ action: ShortcutAction) {
        switch action {
        case .toggleDictation, .pauseDictation, .pasteLastTranscript, .copyLastTranscript, .teachHalo, .switchLanguage,
            .recordMeeting:
            dictation(action)
        // Registered and handled by `QuickAskShortcut` (add-ask D12), never through `install()`.
        case .quickAsk: break
        case .showHaloControls: showHaloControls()
        case .hideWhilePresenting: hideWhilePresenting()
        case .undoAIEdit: undoAIEdit()
        case .openDictations: openDictations()
        case .openToday: openToday()
        case .toggleAlwaysOn, .pauseAlwaysOn: alwaysOn(action)
        }
    }
}

/// Why a stored chord may not reach Halo (add-onboarding-shortcuts D7).
public enum ShortcutConflict: String, Sendable, Equatable {
    /// macOS uses the chord for a system shortcut.
    case system
    /// Another process holds the chord exclusively: a Carbon registration was refused.
    case otherApp

    /// The conflict for one chord. A system shortcut wins; a chord Halo's own session
    /// registrar holds is never a conflict; otherwise a refused probe means another app.
    public static func decide(takenBySystem: Bool, heldBySession: Bool, probeRefused: Bool) -> ShortcutConflict? {
        if takenBySystem { return .system }
        if heldBySession { return nil }
        return probeRefused ? .otherApp : nil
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

    /// This lookup without `actions`: they read as unrecorded, so no surface shows them and no recorder refuses
    /// their chords.
    public func withholding(_ actions: Set<ShortcutAction>) -> ShortcutLookup {
        ShortcutLookup(
            menuKey: { [menuKey] in actions.contains($0) ? nil : menuKey($0) },
            chord: { [chord] in actions.contains($0) ? nil : chord($0) })
    }
}

extension ShortcutAction {
    /// Always-on's two actions (add-always-on D11).
    public static let alwaysOnActions: Set<ShortcutAction> = [.toggleAlwaysOn, .pauseAlwaysOn]
}

public enum DictationShortcuts {
    /// Record Meeting's default chord, Option-Command-R (synthesis 2.8 and 5.5, add-meeting-capture D18). As a global
    /// chord it takes Option-Command-R from apps that bind it in-app (Safari's Reload Page From Origin); the
    /// shortcut is configurable for owners who need the app's chord.
    public static let recordMeetingDefault = SessionHotkey(
        keyCode: UInt32(kVK_ANSI_R), carbonModifiers: UInt32(optionKey | cmdKey))

    /// The default chords, from the same values as the `KeyboardShortcuts.Name` initials, so the
    /// library's shortcut table can check its global rows against them (add-library-views D14).
    /// Toggle, Undo AI Edit and Open Dictations have no default.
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
    /// read and write `UserDefaults.standard` (D4). Tests read only `withheld`, which touches no name.
    @MainActor public static let live = LiveShortcuts()
}

/// The `KeyboardShortcuts` side of `DictationShortcuts` (D4).
@MainActor
public final class LiveShortcuts {
    fileprivate init() {}

    /// What each shortcut runs. `install()` reads it at every press, so the App can set the notch's handlers after
    /// the dictation controller's (improve-notch-island D20).
    public var handlers = ShortcutHandlers()

    /// Actions this build does not offer: never registered with macOS, so their default chords stay free for other
    /// apps, and absent from `lookup`. The App empties it before `install()` when it offers Always-on (add-always-on
    /// D16).
    public var withheld = ShortcutAction.alwaysOnActions

    /// Installs the always-on handlers for every action except pause (Record Meeting among them), and keeps the
    /// pause name disabled: Halo registers the pause chord itself, only during a locked session, through
    /// `SessionKeyRegistrar`.
    public func install() {
        for action in Self.alwaysOn where !withheld.contains(action) {
            KeyboardShortcuts.onKeyDown(for: action.name) { [weak self] in self?.handlers.handle(action) }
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

    /// Every recorded shortcut except the session-only pause chord and Quick Ask, which `QuickAskShortcut`
    /// registers only after the user agreed to it (add-ask D12).
    private static let alwaysOn = ShortcutAction.allCases.filter { $0 != .pauseDictation && $0 != .quickAsk }

    /// Disables (`true`) or re-enables (`false`) the always-on shortcuts while the onboarding
    /// Shortcuts step shows (D4). Pause stays disabled either way, as `install()`
    /// leaves it. KeyboardShortcuts keeps disabled names in memory only, so a quit or crash
    /// never leaves a shortcut off.
    public func suspend(_ on: Bool) {
        // Quick Ask too, so its probe never reads Halo's own registration as another app's; enabling it again
        // registers it only while `QuickAskShortcut` holds a handler.
        let names = (Self.alwaysOn + [.quickAsk]).map(\.name)
        if on {
            KeyboardShortcuts.disable(names)
        } else {
            KeyboardShortcuts.enable(names)
        }
        KeyboardShortcuts.disable(ShortcutAction.pauseDictation.name)
    }

    /// The conflicts of the stored chords (D7).
    /// `sessionHeld` holds the chords Halo's session key registrar has registered right now;
    /// they are skipped. Any other chord that is not a system shortcut is probed with a
    /// Carbon register then unregister, so call it while `suspend(true)` is in effect, or
    /// Halo's own registrations would read as another app's.
    public func conflicts(sessionHeld: Set<SessionHotkey>) -> [ShortcutAction: ShortcutConflict] {
        let probe = CarbonSessionHotkeys { _ in }
        var result: [ShortcutAction: ShortcutConflict] = [:]
        for action in ShortcutAction.allCases where !withheld.contains(action) {
            guard let shortcut = KeyboardShortcuts.getShortcut(for: action.name) else { continue }
            let chord = SessionHotkey(shortcut)
            let takenBySystem = shortcut.isTakenBySystem
            let heldBySession = sessionHeld.contains(chord)
            var probeRefused = false
            if !takenBySystem, !heldBySession {
                probeRefused = !probe.register(chord)
                probe.unregister(chord)
            }
            result[action] = ShortcutConflict.decide(
                takenBySystem: takenBySystem, heldBySession: heldBySession, probeRefused: probeRefused)
        }
        return result
    }

    /// Reset Settings: every action's shortcut back to its default chord (none for Toggle and Teach Halo). The pause
    /// name stays disabled, since Halo registers that chord itself during a locked session.
    public func resetToDefaults() {
        KeyboardShortcuts.reset(ShortcutAction.allCases.map(\.name))
        KeyboardShortcuts.disable(ShortcutAction.pauseDictation.name)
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
            chord: { action in KeyboardShortcuts.getShortcut(for: action.name).map(SessionHotkey.init) }
        ).withholding(withheld)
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
        case .recordMeeting: .recordMeeting
        case .teachHalo: .teachHalo
        case .switchLanguage: .switchLanguage
        case .openToday: .openToday
        case .quickAsk: .quickAsk
        case .showHaloControls: .showHaloControls
        case .hideWhilePresenting: .hideWhilePresenting
        case .undoAIEdit: .undoAIEdit
        case .openDictations: .openDictations
        case .toggleAlwaysOn: .toggleAlwaysOn
        case .pauseAlwaysOn: .pauseAlwaysOn
        }
    }
}

extension ShortcutAction {
    /// The one source of the default chords: the names' initials and `defaultChords`.
    fileprivate var defaultShortcut: KeyboardShortcuts.Shortcut? {
        switch self {
        // Unset, so they cannot take a chord another app uses (add-notes-editor D16).
        case .toggleDictation, .teachHalo, .switchLanguage, .openToday: nil
        // Control-Shift-Space (spike S1: Option-Space is not reliably Halo's to take).
        case .pauseDictation: .init(.space, modifiers: [.control, .shift])
        case .pasteLastTranscript: .init(.v, modifiers: [.control, .command])
        case .copyLastTranscript: .init(.c, modifiers: [.control, .command])
        case .recordMeeting:
            .init(
                carbonKeyCode: Int(DictationShortcuts.recordMeetingDefault.keyCode),
                carbonModifiers: Int(DictationShortcuts.recordMeetingDefault.carbonModifiers))
        // Stored as the name's initial so the dictation recorder refuses it; registered only once seen (add-ask D12).
        case .quickAsk: .init(.k, modifiers: [.control, .command])
        // The first candidate of improve-notch-island D20 that Halo's tables do not refuse (task 11.1):
        // Control-Shift-Command-N for Show Halo Controls, Control-Shift-Command-H for Hide While Presenting.
        case .showHaloControls: .init(.n, modifiers: [.control, .shift, .command])
        case .hideWhilePresenting: .init(.h, modifiers: [.control, .shift, .command])
        case .undoAIEdit, .openDictations: nil
        // Always-on (add-always-on D11). Neither chord is in Halo's table today, and neither uses
        // Control-Option, which VoiceOver reserves.
        case .toggleAlwaysOn: .init(.o, modifiers: [.control, .shift, .command])
        case .pauseAlwaysOn: .init(.a, modifiers: [.control, .shift, .command])
        }
    }
}

extension KeyboardShortcuts.Name {
    fileprivate static let toggleDictation = Self("toggleDictation")
    fileprivate static let openToday = Self("openToday")
    fileprivate static let switchLanguage = Self("switchLanguage")
    fileprivate static let pauseDictation = Self(
        "pauseDictation", initial: ShortcutAction.pauseDictation.defaultShortcut)
    fileprivate static let pasteLastTranscript = Self(
        "pasteLastTranscript", initial: ShortcutAction.pasteLastTranscript.defaultShortcut)
    fileprivate static let copyLastTranscript = Self(
        "copyLastTranscript", initial: ShortcutAction.copyLastTranscript.defaultShortcut)
    fileprivate static let recordMeeting = Self(
        "recordMeeting", initial: ShortcutAction.recordMeeting.defaultShortcut)
    fileprivate static let teachHalo = Self("teachHalo")
    fileprivate static let quickAsk = Self("quickAsk", initial: ShortcutAction.quickAsk.defaultShortcut)
    fileprivate static let showHaloControls = Self(
        "showHaloControls", initial: ShortcutAction.showHaloControls.defaultShortcut)
    fileprivate static let hideWhilePresenting = Self(
        "hideWhilePresenting", initial: ShortcutAction.hideWhilePresenting.defaultShortcut)
    fileprivate static let undoAIEdit = Self("undoAIEdit")
    fileprivate static let openDictations = Self("openDictations")
    fileprivate static let toggleAlwaysOn = Self(
        "toggleAlwaysOn", initial: ShortcutAction.toggleAlwaysOn.defaultShortcut)
    fileprivate static let pauseAlwaysOn = Self(
        "pauseAlwaysOn", initial: ShortcutAction.pauseAlwaysOn.defaultShortcut)
}
