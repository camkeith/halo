import HaloCore
import SwiftUI

/// The one description of the user's shortcuts (add-onboarding-shortcuts D10), read by the onboarding step, the
/// Complete summary, the Keyboard Shortcuts window and the menu bar subtitle, so the keys never disagree. Built from
/// plain values: the instructed key (D20), the key behavior, Fn + Space, and each recorded chord as the menu draws
/// it, so a cap shows the character of the current keyboard layout.
public struct ShortcutSheet: Sendable, Equatable {
    /// When "Give a command" works: in a note, and on text selected in another app outside the store edition, which
    /// has no Accessibility API (add-voice-commands slice 2).
    static let commandCondition =
        HaloEdition.isAppStore ? "While you hold, in a note" : "While you hold, in a note or on selected text"

    public struct Row: Sendable, Equatable, Identifiable {
        /// `hold`, `lock` or `cancel`, a `ShortcutAction` raw value for a recorded shortcut, or `window.<meaning>`.
        public let id: String
        public let label: String
        /// When the shortcut works, as a caption ("While hands-free"), or nil.
        public let condition: String?
        /// Alternatives, each a group of caps pressed together; empty when the shortcut is not set.
        public let caps: [[KeyCap]]

        public init(id: String, label: String, condition: String? = nil, caps: [[KeyCap]]) {
            self.id = id
            self.label = label
            self.condition = condition
            self.caps = caps
        }

        /// A recorded shortcut that has been cleared: the row shows "Not set" instead of caps.
        public var notSet: Bool { caps.isEmpty }
    }

    /// A shortcut recorded for an action the sheet does not name itself.
    public struct Recorded: Sendable, Equatable {
        public let id: String
        public let title: String
        public let chord: KeyChord

        public init(id: String, title: String, chord: KeyChord) {
            self.id = id
            self.title = title
            self.chord = chord
        }
    }

    public let dictation: [Row]
    public let window: [Row]
    /// The Start or Stop Dictation item's subtitle in the menu bar menu (D13).
    public let menuSubtitle: String

    public init(dictation: [Row], window: [Row], menuSubtitle: String) {
        self.dictation = dictation
        self.window = window
        self.menuSubtitle = menuSubtitle
    }

    public static let notSetText = "Not set"
    public static let dictationTitle = "Dictation"
    public static let windowTitle = "In Halo's windows"
    public static let changeTitle = "Change Shortcuts…"
    /// A window row's caption while VoiceOver runs and takes its chord (add-notes-live-editing D15).
    public static let voiceOverChord = "VoiceOver uses this chord. Use the menu instead."

    /// The sheet for the instructed `key`. `keySpace` is Fn + Space (it applies only while the key is Fn);
    /// `toggle`, `pause`, `paste` and `copy` are the recorded chords (nil when not recorded); `others` are the
    /// remaining actions with a recorded chord; `windowRows` is the shortcut table, of which the bound menu rows
    /// become the window rows. While VoiceOver runs, a window row whose chord holds both Control and Option says to
    /// use the menu (add-notes-live-editing D15). `commands` is false while voice commands are off or VoiceOver has
    /// their keys.
    public static func make(
        key: DictationSettingsViewState.Key,
        behavior: DictationSettingsViewState.KeyBehavior,
        keySpace: Bool,
        toggle: KeyChord?,
        pause: KeyChord?,
        paste: KeyChord?,
        copy: KeyChord?,
        others: [Recorded] = [],
        windowRows: [ShortcutEntry],
        reservedByVoiceOver: Bool = false,
        voiceOverRunning: Bool = false,
        commands: Bool = false
    ) -> ShortcutSheet {
        func caps(_ chord: KeyChord?) -> [[KeyCap]] { chord.map { [KeyCap.caps(for: $0)] } ?? [] }

        let condition = reservedByVoiceOver ? "VoiceOver uses these keys" : nil
        var rows: [Row] = []
        switch behavior {
        case .hold:
            rows.append(Row(id: "hold", label: "Hold to talk", condition: condition, caps: [KeyCap.hold(key: key)]))
            var lock = [KeyCap.twice(key: key)]
            if keySpace, key == .fn { lock.append([.fn, .space]) }
            rows.append(Row(id: "lock", label: "Lock hands-free", condition: condition, caps: lock))
        case .tap:
            rows.append(
                Row(id: "hold", label: "Tap to start and stop", condition: condition, caps: [KeyCap.hold(key: key)]))
        }
        if commands, !reservedByVoiceOver {
            rows.append(
                Row(
                    id: "command", label: "Give a command", condition: Self.commandCondition,
                    caps: [KeyCap.command(key: key)]))
        }
        if let toggle {
            rows.append(Row(id: "toggleDictation", label: "Start or stop", caps: caps(toggle)))
        }
        rows.append(
            Row(id: "pauseDictation", label: "Pause or resume", condition: "While hands-free", caps: caps(pause)))
        rows.append(Row(id: "cancel", label: "Cancel", condition: "While dictating", caps: [[.escape]]))
        rows.append(Row(id: "pasteLastTranscript", label: "Paste last", caps: caps(paste)))
        rows.append(Row(id: "copyLastTranscript", label: "Copy last", caps: caps(copy)))
        for other in others {
            rows.append(Row(id: other.id, label: other.title, caps: caps(other.chord)))
        }

        // One row per meaning, so row ids stay unique: a chord with an alternate (Zoom In on ⌘+ and ⌘=) shows both.
        var window: [Row] = []
        for entry in windowRows where entry.status == .bound && entry.scope == .menu {
            let id = "window.\(entry.meaning)"
            if let index = window.firstIndex(where: { $0.id == id }) {
                let row = window[index]
                window[index] = Row(
                    id: id, label: row.label, condition: row.condition, caps: row.caps + caps(entry.chord))
            } else {
                let taken = voiceOverRunning && LibraryShortcuts.isVoiceOverChord(entry.chord)
                window.append(
                    Row(
                        id: id, label: entry.meaning, condition: taken ? Self.voiceOverChord : nil,
                        caps: caps(entry.chord)))
            }
        }

        let subtitle =
            reservedByVoiceOver ? "VoiceOver uses\nControl and Option" : menuSubtitle(key: key, behavior: behavior)
        return ShortcutSheet(dictation: rows, window: window, menuSubtitle: subtitle)
    }

    /// "Hold Fn", then "double-tap to lock" on a second line, or "Tap Right Command", then "to start and stop", for
    /// tap behavior. Two lines, because on one line the longer keys widen the menu by up to 40 pt (D13, measured
    /// with `NSMenu.size` on macOS 26.1).
    public static func menuSubtitle(
        key: DictationSettingsViewState.Key, behavior: DictationSettingsViewState.KeyBehavior
    ) -> String {
        switch behavior {
        case .hold: "Hold \(key.name)\ndouble-tap to lock"
        case .tap: "Tap \(key.name)\nto start and stop"
        }
    }
}

/// The Keyboard Shortcuts window's content (D12): the Dictation and "In Halo's windows" sections as labels and
/// key caps, then Change Shortcuts…, which calls `change`. The window owns the scroll view and the ground.
public struct ShortcutSheetView: View {
    private let sheet: ShortcutSheet
    private let change: () -> Void

    public init(sheet: ShortcutSheet, change: @escaping () -> Void) {
        self.sheet = sheet
        self.change = change
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Layout.sectionGap) {
            section(ShortcutSheet.dictationTitle, rows: sheet.dictation)
            if !sheet.window.isEmpty {
                section(ShortcutSheet.windowTitle, rows: sheet.window)
            }
            Button(ShortcutSheet.changeTitle, action: change)
                .buttonStyle(HaloButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ title: String, rows: [ShortcutSheet.Row]) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                ForEach(rows) { row in
                    ShortcutSheetRowView(row: row)
                }
            }
        }
    }
}

/// A label (with its condition under it) and the row's caps, alternatives joined by "or".
struct ShortcutSheetRowView: View {
    let row: ShortcutSheet.Row

    var body: some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(row.label)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                if let condition = row.condition {
                    Text(condition)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink3.color)
                }
            }
            Spacer(minLength: HaloTokens.Spacing.md)
            if row.notSet {
                Text(ShortcutSheet.notSetText)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            } else {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    ForEach(Array(row.caps.enumerated()), id: \.offset) { index, group in
                        if index > 0 {
                            Text("or")
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink3.color)
                                .accessibilityHidden(true)
                        }
                        KeyCapGroup(group)
                    }
                }
            }
        }
        .frame(minHeight: HaloTokens.Layout.compactRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [row.label]
        if let condition = row.condition { parts.append(condition) }
        parts.append(
            row.notSet
                ? ShortcutSheet.notSetText
                : row.caps.map(KeyCap.accessibilityLabel).joined(separator: ", or "))
        return parts.joined(separator: ". ")
    }
}
