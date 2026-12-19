import SwiftUI

/// One phase of the Shortcuts step's demonstration (add-onboarding-shortcuts D6): the dictation key's cap and the
/// rehearsal bar on the plate. The script is hold to talk, then double-tap to lock: about 6 s, played once on entry
/// and again on Replay. The App sequences the phases on its clock; fixtures hold one phase still.
public enum ShortcutsDemoPhase: String, Sendable, Equatable, CaseIterable {
    case holdDown, holdWriting, holdReady, rest, firstTap, tapGap, secondTap, locked, stopTap, lockWriting, lockReady

    /// Which of the plate's two labels takes ink.
    public enum Emphasis: Sendable, Equatable {
        case hold, lock
    }

    /// Whether the key cap above the bar is pressed.
    public var keyDown: Bool {
        switch self {
        case .holdDown, .firstTap, .secondTap, .stopTap: true
        default: false
        }
    }

    /// What the rehearsal bar shows.
    public var barKind: FloatingBarKind {
        switch self {
        case .holdDown: .listening(labeled: false)
        case .holdWriting: .writing(labeled: false)
        case .holdReady: .ready(labeled: false)
        case .rest, .firstTap, .tapGap, .secondTap: .hidden
        case .locked, .stopTap: .listening(labeled: true)
        case .lockWriting: .writing(labeled: true)
        case .lockReady: .ready(labeled: true)
        }
    }

    public var emphasis: Emphasis? {
        switch self {
        case .holdDown, .holdWriting, .holdReady: .hold
        case .rest: nil
        case .firstTap, .tapGap, .secondTap, .locked, .stopTap, .lockWriting, .lockReady: .lock
        }
    }

    /// How long the phase holds, in seconds.
    public var duration: TimeInterval {
        switch self {
        case .holdDown, .locked: 1.4
        case .holdWriting, .lockWriting, .rest: 0.6
        case .holdReady, .lockReady: 0.5
        case .firstTap, .tapGap, .secondTap: 0.12
        case .stopTap: 0.15
        }
    }
}

/// The Shortcuts step's state (add-onboarding-shortcuts D3, D5 to D8): the four key cards, the practice list built
/// from the shortcut sheet, the key and chord conflicts, the open recorder, and the plate's demo stage.
public struct ShortcutsStepState: Sendable, Equatable {
    public typealias Key = DictationSettingsViewState.Key

    /// A recorded chord that cannot reach Halo (D7 rules 3 and 4).
    public enum ChordConflict: String, Sendable, Equatable, CaseIterable {
        case system, otherApp

        public var line: String {
            switch self {
            case .system: "macOS uses this shortcut."
            case .otherApp: "Another app uses this shortcut."
            }
        }

        /// The written path to the fix; nil when no pane holds it.
        public var guideLine: String? {
            switch self {
            case .system: "System Settings › Keyboard › Keyboard Shortcuts…"
            case .otherApp: nil
            }
        }
    }

    /// Why the chosen key may not start dictation (D7 rules 1 and 2).
    public enum KeyConflict: Sendable, Equatable {
        case globe(GlobeKey)
        case voiceOver
    }

    public struct Card: Sendable, Equatable, Identifiable {
        public let key: Key
        public let caps: [KeyCap]
        public let selected: Bool
        public let down: Bool
        public var id: String { key.rawValue }
        public var name: String { key.name }
    }

    public struct PracticeRow: Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String
        /// "While hands-free", "While dictating", or nil.
        public let condition: String?
        /// The row's primary caps; empty when the shortcut is not set.
        public let caps: [KeyCap]
        public let practiced: Bool
        /// The condition caption steps up to ink for a second after a press with nothing to act on (D5).
        public let emphasized: Bool
        /// The caps are lit because the shortcut is held.
        public let down: Bool
        public let conflict: ChordConflict?
        /// Pause, Paste last and Copy last offer Change (D8).
        public let changeable: Bool
        /// The recorder replaces the caps while it edits.
        public let recording: Bool

        public var notSet: Bool { caps.isEmpty }

        /// "Pause or resume works.", posted when the row becomes practiced (D16).
        public var practicedAnnouncement: String { "\(label) works." }
    }

    /// The sheet rows the step practices, in the sheet's order (D5). Toggle stays in Settings (D8).
    public static let practiceIDs = [
        "hold", "lock", "pauseDictation", "cancel", "pasteLastTranscript", "copyLastTranscript",
    ]
    /// The rows with a recorded chord the step can change (D8).
    public static let changeableIDs: Set<String> = ["pauseDictation", "pasteLastTranscript", "copyLastTranscript"]

    public static let changeTitle = "Change"
    public static let useControlOptionTitle = "Use Control and Option"
    public static let replayTitle = "Replay"
    public static let keyboardShortcutsTitle = "Keyboard Shortcuts"
    public static let voiceOverLine =
        "VoiceOver uses Control and Option, so they won't start dictation while it runs. Choose another key to "
        + "dictate with VoiceOver."
    public static let demoAccessibilityLabel = "Demonstration: hold to talk, double-tap to lock"

    /// The stored dictation key: the selected card.
    public var selectedKey: Key
    /// The key Halo tells the user to press (D20); the sheet and the plate's cap name it.
    public var instructedKey: Key
    /// The sheet built for the instructed key (D10).
    public var sheet: ShortcutSheet
    /// Dictation keys physically down in the onboarding window (D3).
    public var keysDown: Set<Key>
    /// Sheet row ids whose chord is held.
    public var chordsDown: Set<String>
    public var practiced: Set<String>
    public var emphasized: Set<String>
    public var chordConflicts: [String: ChordConflict]
    public var globe: GlobeKey
    /// The Globe fix's written path (the Keyboard pane's guide lines).
    public var globeGuideLines: [String]
    public var voiceOver: Bool
    /// The row id whose recorder is open.
    public var recording: String?
    /// The demonstration's phase while it plays; nil once it ended or practice took the plate.
    public var demo: ShortcutsDemoPhase?
    /// The rehearsal bar on the plate, for the demonstration and the practice alike.
    public var bar: FloatingBarModel

    public init(
        selectedKey: Key,
        instructedKey: Key? = nil,
        sheet: ShortcutSheet,
        keysDown: Set<Key> = [],
        chordsDown: Set<String> = [],
        practiced: Set<String> = [],
        emphasized: Set<String> = [],
        chordConflicts: [String: ChordConflict] = [:],
        globe: GlobeKey = .doNothing,
        globeGuideLines: [String] = [],
        voiceOver: Bool = false,
        recording: String? = nil,
        demo: ShortcutsDemoPhase? = nil,
        bar: FloatingBarModel = .hidden
    ) {
        self.selectedKey = selectedKey
        self.instructedKey = instructedKey ?? selectedKey
        self.sheet = sheet
        self.keysDown = keysDown
        self.chordsDown = chordsDown
        self.practiced = practiced
        self.emphasized = emphasized
        self.chordConflicts = chordConflicts
        self.globe = globe
        self.globeGuideLines = globeGuideLines
        self.voiceOver = voiceOver
        self.recording = recording
        self.demo = demo
        self.bar = bar
    }

    // MARK: Cards (D3)

    public var cards: [Card] {
        Key.allCases.map {
            Card(key: $0, caps: KeyCap.hold(key: $0), selected: $0 == selectedKey, down: keysDown.contains($0))
        }
    }

    // MARK: Practice list (D5, D8)

    public var rows: [PracticeRow] {
        sheet.dictation
            .filter { Self.practiceIDs.contains($0.id) }
            .map { row in
                PracticeRow(
                    id: row.id, label: row.label, condition: row.condition, caps: row.caps.first ?? [],
                    practiced: practiced.contains(row.id), emphasized: emphasized.contains(row.id),
                    down: chordsDown.contains(row.id), conflict: chordConflicts[row.id],
                    changeable: Self.changeableIDs.contains(row.id), recording: recording == row.id)
            }
    }

    // MARK: Conflicts (D7)

    public var keyConflict: KeyConflict? {
        if selectedKey == .fn, globe != .doNothing, globe != .notRead { return .globe(globe) }
        if selectedKey == .controlOption, voiceOver { return .voiceOver }
        return nil
    }

    public var keyConflictLine: String? {
        switch keyConflict {
        case .globe(let globe): globe.advice
        case .voiceOver: Self.voiceOverLine
        case nil: nil
        }
    }

    public var keyConflictGuideLines: [String] {
        if case .globe = keyConflict { return globeGuideLines }
        return []
    }

    /// Open Keyboard Settings and Use Control and Option show with the Globe conflict.
    public var offersGlobeFix: Bool {
        if case .globe = keyConflict { return true }
        return false
    }

    public var offersControlOptionFix: Bool { offersGlobeFix && !voiceOver }

    // MARK: Plate stage (D6)

    /// The instructed key's caps above the bar.
    public var stageCaps: [KeyCap] { KeyCap.hold(key: instructedKey) }

    public var stageKeyDown: Bool { demo?.keyDown ?? keysDown.contains(instructedKey) }

    /// The two labels under the bar: hold (or tap), then lock when the behavior has one.
    public var stageLabels: [(emphasis: ShortcutsDemoPhase.Emphasis, text: String)] {
        let hold = sheet.dictation.first { $0.id == "hold" }?.label ?? "Hold to talk"
        guard sheet.dictation.contains(where: { $0.id == "lock" }) else { return [(.hold, hold)] }
        return [(.hold, hold), (.lock, "Double-tap to lock")]
    }

    /// The label that takes ink: the demo's phase, or what the practice bar shows (a narrow bar is a hold, a
    /// labeled one hands-free). With tap behavior there is one label, and it follows every session.
    public var stageEmphasis: ShortcutsDemoPhase.Emphasis? {
        let emphasis: ShortcutsDemoPhase.Emphasis?
        if let demo {
            emphasis = demo.emphasis
        } else {
            switch bar.kind {
            case .listening(let labeled), .writing(let labeled), .ready(let labeled), .paused(let labeled):
                emphasis = labeled ? .lock : .hold
            // The rehearsal bar never shows a meeting (add-meeting-capture D15).
            case .hidden, .notice, .meeting, .meetingNotice:
                emphasis = nil
            }
        }
        guard let emphasis else { return nil }
        return stageLabels.count == 1 ? .hold : emphasis
    }
}

/// The Shortcuts step's actions (add-onboarding-shortcuts D3, D6 to D9, D17). Defaults do nothing, for fixtures.
public struct ShortcutsStepActions: Sendable {
    public var chooseKey: @MainActor @Sendable (DictationSettingsViewState.Key) -> Void
    public var replay: @MainActor @Sendable () -> Void
    public var openKeyboardSettings: @MainActor @Sendable () -> Void
    public var useControlOption: @MainActor @Sendable () -> Void
    /// Change on a row: opens that row's recorder.
    public var change: @MainActor @Sendable (String) -> Void
    /// Complete's Keyboard Shortcuts button.
    public var showKeyboardShortcuts: @MainActor @Sendable () -> Void
    /// The rehearsal bar's level in dBFS, read by the hourglass while it listens (D5 `PracticeLevel`).
    public var level: @MainActor @Sendable () -> Double
    /// The App's shortcut recorder for a row id, so HaloUI never imports KeyboardShortcuts (D8).
    public var recorder: @MainActor @Sendable (String) -> AnyView

    public init(
        chooseKey: @escaping @MainActor @Sendable (DictationSettingsViewState.Key) -> Void = { _ in },
        replay: @escaping @MainActor @Sendable () -> Void = {},
        openKeyboardSettings: @escaping @MainActor @Sendable () -> Void = {},
        useControlOption: @escaping @MainActor @Sendable () -> Void = {},
        change: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        showKeyboardShortcuts: @escaping @MainActor @Sendable () -> Void = {},
        level: @escaping @MainActor @Sendable () -> Double = { FloatingBarMotion.stoppedLevelDBFS },
        recorder: @escaping @MainActor @Sendable (String) -> AnyView = { _ in AnyView(EmptyView()) }
    ) {
        self.chooseKey = chooseKey
        self.replay = replay
        self.openKeyboardSettings = openKeyboardSettings
        self.useControlOption = useControlOption
        self.change = change
        self.showKeyboardShortcuts = showKeyboardShortcuts
        self.level = level
        self.recorder = recorder
    }
}

/// The Complete step's "Your shortcuts" block (D9): the hold (or tap) cell with the listener's status, and the lock
/// cell, from the sheet.
public struct ShortcutsSummary: Sendable, Equatable {
    public struct Cell: Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String
        public let caps: [KeyCap]
        public let status: HealthStatus?
        public let statusText: String?
    }

    public static let title = "Your shortcuts"

    public let cells: [Cell]

    /// `status` and `statusText` are the listener's ("Ready", "Off").
    public init(sheet: ShortcutSheet, status: HealthStatus, statusText: String) {
        cells = sheet.dictation.compactMap { row in
            switch row.id {
            case "hold":
                Cell(
                    id: row.id, label: row.label, caps: row.caps.first ?? [], status: status, statusText: statusText)
            case "lock":
                Cell(id: row.id, label: row.label, caps: row.caps.first ?? [], status: nil, statusText: nil)
            default:
                nil
            }
        }
    }

    public var accessibilityLabel: String {
        cells.map { cell in
            var parts = [cell.label, KeyCap.accessibilityLabel(cell.caps)]
            if let statusText = cell.statusText { parts.append(statusText) }
            return parts.joined(separator: ", ")
        }
        .joined(separator: "; ")
    }
}

extension OnboardingViewState {
    /// Complete's "Your shortcuts" block: the sheet with the shortcuts row's listener status; nil without either.
    public var shortcutsSummary: ShortcutsSummary? {
        guard let completionSheet else { return nil }
        for row in completion {
            if case .shortcuts(let status) = row.kind {
                return ShortcutsSummary(sheet: completionSheet, status: status, statusText: row.value)
            }
        }
        return nil
    }
}
