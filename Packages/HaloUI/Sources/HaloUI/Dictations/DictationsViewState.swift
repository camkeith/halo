import Foundation

// The Dictations section's values (add-dictation-history D10): pure inputs in, display state out. No store and no
// HaloData import; the App maps its records into the inputs below, and fixtures build them from fixed values.

/// A speech engine the user can retry with: its raw id and its display name ("Parakeet TDT v2").
public struct DictationEngineOption: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Fineness as `HaloCore.Fineness` words it (D6). HaloUI does not measure; it only shows.
public struct DictationFineness: Equatable, Sendable {
    public let perMille: Int
    /// "100% your words" or "96% your words, 4% cleaned up".
    public let line: String
    /// "96% your words", nil at 1000.
    public let compactLine: String?
    /// "fineness 962".
    public let popover: String

    public init(perMille: Int, line: String, compactLine: String?, popover: String) {
        self.perMille = perMille
        self.line = line
        self.compactLine = compactLine
        self.popover = popover
    }
}

/// Where a dictation is in its life, as the list shows it.
public enum DictationItemStatus: Equatable, Sendable {
    case done
    case untranscribed
}

/// How a dictation settled.
public enum DictationItemOutcome: Equatable, Sendable {
    case inserted, insertedUnverified, copied, held, cancelled, failed, recovered
}

/// What happened to a dictation's audio.
public enum DictationAudio: Equatable, Sendable {
    case available
    /// Deleted by an audio window. The window that deleted it is not kept, and the setting may have changed since,
    /// so no window is named.
    case deleted
    /// Recovery found a damaged frame before the last one.
    case unreadable
}

/// A transcription running or failed for one item (D9).
public enum DictationTranscription: Equatable, Sendable {
    case idle
    case running
    /// The engine's display name.
    case failed(engine: String)
}

/// One list row's inputs, from a stored summary.
public struct DictationRowInput: Equatable, Sendable, Identifiable {
    public var id: String
    public var createdAt: Date
    public var fieldGroupID: UUID?
    /// At most 200 characters of the shown text; empty when not transcribed.
    public var preview: String
    public var appName: String?
    public var audioMilliseconds: Int?
    public var status: DictationItemStatus
    public var outcome: DictationItemOutcome?
    public var recovered: Bool
    public var fineness: DictationFineness?
    public var canPlay: Bool
    public var retryEngines: [DictationEngineOption]
    /// Nil when cleaned equals raw (D7); otherwise whether the AI edit is undone.
    public var aiEditUndone: Bool?
    public var transcribing: Bool
    /// The short title Halo wrote (add-notes-ai D17); nil leaves the row as it was, showing the item's own words.
    public var writtenTitle: String?

    public init(
        id: String, createdAt: Date, preview: String, appName: String? = nil, audioMilliseconds: Int? = nil,
        status: DictationItemStatus = .done, outcome: DictationItemOutcome? = .inserted, recovered: Bool = false,
        fineness: DictationFineness? = nil, canPlay: Bool = true, retryEngines: [DictationEngineOption] = [],
        aiEditUndone: Bool? = nil, transcribing: Bool = false, fieldGroupID: UUID? = nil,
        writtenTitle: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.fieldGroupID = fieldGroupID
        self.preview = preview
        self.appName = appName
        self.audioMilliseconds = audioMilliseconds
        self.status = status
        self.outcome = outcome
        self.recovered = recovered
        self.fineness = fineness
        self.canPlay = canPlay
        self.retryEngines = retryEngines
        self.aiEditUndone = aiEditUndone
        self.transcribing = transcribing
        self.writtenTitle = writtenTitle
    }
}

/// What made a change in a dictation's text (add-personalization D10), as the library logged it.
public enum DictationReplacementKind: Equatable, Sendable {
    case ctc, exact, alias, fuzzy, snippet
}

/// Where the replacing words came from.
public enum DictationReplacementSource: Equatable, Sendable {
    case dictionary, screen, learned, snippet
}

/// One stored replacement of the selected dictation (D10). `occurrence` counts from 0: which literal match of
/// `replacement` in the shown text this change is.
public struct DictationReplacementInput: Equatable, Sendable {
    public var ordinal: Int
    public var original: String
    public var replacement: String
    public var occurrence: Int
    public var kind: DictationReplacementKind
    public var source: DictationReplacementSource
    /// A snippet's `{clipboard}` had no text.
    public var clipboardMissing: Bool
    public var undone: Bool
    /// A name on screen that is not in the dictionary yet: the popover and the row offer Add to Dictionary.
    public var canAddToDictionary: Bool

    public init(
        ordinal: Int, original: String, replacement: String, occurrence: Int = 0,
        kind: DictationReplacementKind, source: DictationReplacementSource, clipboardMissing: Bool = false,
        undone: Bool = false, canAddToDictionary: Bool = false
    ) {
        self.ordinal = ordinal
        self.original = original
        self.replacement = replacement
        self.occurrence = occurrence
        self.kind = kind
        self.source = source
        self.clipboardMissing = clipboardMissing
        self.undone = undone
        self.canAddToDictionary = canAddToDictionary
    }
}

/// One spelling Correct… taught Halo (D11): Halo writes `right` for `wrong`.
public struct DictationLearnedPair: Equatable, Sendable {
    public var wrong: String
    public var right: String

    public init(wrong: String, right: String) {
        self.wrong = wrong
        self.right = right
    }
}

/// The selected dictation's inputs, from its full record.
public struct DictationDetailInput: Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var rawText: String
    public var cleanedText: String
    public var aiEditUndone: Bool
    public var status: DictationItemStatus
    public var outcome: DictationItemOutcome?
    public var recovered: Bool
    public var appName: String?
    public var audioMilliseconds: Int?
    /// Display name of the language ("English").
    public var language: String?
    /// Display name of the engine that produced the current text.
    public var engine: String?
    public var decodeMilliseconds: Int?
    /// Fineness of the shown text against the raw text.
    public var fineness: DictationFineness?
    public var cleanupRan: Bool
    /// Display name of the engine behind the kept previous transcript; nil when there is none.
    public var previousEngine: String?
    public var audio: DictationAudio
    public var retryEngines: [DictationEngineOption]
    /// True when this dictation is the controller's most recent transcript (Paste Last Transcript).
    public var isLastTranscript: Bool
    public var isPlaying: Bool
    /// Seconds played so far.
    public var playbackPosition: Double
    public var transcription: DictationTranscription
    /// True while Copy shows its confirmation after a successful write.
    public var copied: Bool
    /// The text saved by Correct… or a replacement's Undo; it wins over the cleaned and raw text (D23).
    public var correctedText: String?
    /// The stored replacements, undone ones included.
    public var replacements: [DictationReplacementInput]
    /// What the last Correct… of this dictation taught Halo; empty when nothing (or it went with the selection).
    public var learned: [DictationLearnedPair]
    /// True while a Retry waits for the user to accept losing the corrected text (D23).
    public var confirmingRetry: Bool
    /// Correct… was chosen from a menu for this dictation: the detail opens its sheet once (D11).
    public var opensCorrect = false
    /// The transcript player (add-transcript-player D7); nil hides the row.
    public var player: TranscriptPlayerState?
    /// The short title Halo wrote (add-notes-ai D17); nil keeps the day as the heading.
    public var writtenTitle: String?

    public init(
        id: String, createdAt: Date, rawText: String, cleanedText: String? = nil, aiEditUndone: Bool = false,
        status: DictationItemStatus = .done, outcome: DictationItemOutcome? = .inserted, recovered: Bool = false,
        appName: String? = nil, audioMilliseconds: Int? = nil, language: String? = nil, engine: String? = nil,
        decodeMilliseconds: Int? = nil, fineness: DictationFineness? = nil, cleanupRan: Bool = false,
        previousEngine: String? = nil, audio: DictationAudio = .available,
        retryEngines: [DictationEngineOption] = [], isLastTranscript: Bool = false, isPlaying: Bool = false,
        playbackPosition: Double = 0, transcription: DictationTranscription = .idle, copied: Bool = false,
        correctedText: String? = nil, replacements: [DictationReplacementInput] = [],
        learned: [DictationLearnedPair] = [], confirmingRetry: Bool = false, opensCorrect: Bool = false,
        player: TranscriptPlayerState? = nil, writtenTitle: String? = nil
    ) {
        self.player = player
        self.writtenTitle = writtenTitle
        self.id = id
        self.createdAt = createdAt
        self.rawText = rawText
        self.cleanedText = cleanedText ?? rawText
        self.aiEditUndone = aiEditUndone
        self.status = status
        self.outcome = outcome
        self.recovered = recovered
        self.appName = appName
        self.audioMilliseconds = audioMilliseconds
        self.language = language
        self.engine = engine
        self.decodeMilliseconds = decodeMilliseconds
        self.fineness = fineness
        self.cleanupRan = cleanupRan
        self.previousEngine = previousEngine
        self.audio = audio
        self.retryEngines = retryEngines
        self.isLastTranscript = isLastTranscript
        self.isPlaying = isPlaying
        self.playbackPosition = playbackPosition
        self.transcription = transcription
        self.copied = copied
        self.correctedText = correctedText
        self.replacements = replacements
        self.learned = learned
        self.confirmingRetry = confirmingRetry
        self.opensCorrect = opensCorrect
    }

    /// The text the user sees: the corrected text, else the cleaned text unless the AI edit was undone (D7, D23).
    public var shownText: String { correctedText ?? (aiEditUndone ? rawText : cleanedText) }
}

/// Whether the section can list at all.
public enum DictationsAvailability: Equatable, Sendable {
    case ready
    case loading
    /// "Keep dictations" is "Don't keep".
    case historyOff
    /// The encrypted library is not open (R3).
    case libraryLocked
    /// The encrypted library is not open and its disk is nearly full (QA RES-3).
    case libraryOutOfSpace
    /// The library is open but its dictations could not be read; Try Again reads them again (QA F12).
    case unavailable
}

/// Formatting context: tests pass fixed values; the App passes the user's.
public struct DictationsClock: Sendable {
    public var now: Date
    public var locale: Locale
    public var timeZone: TimeZone
    public var calendar: Calendar

    public init(now: Date, locale: Locale, timeZone: TimeZone, calendar: Calendar = Calendar(identifier: .gregorian)) {
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
        var calendar = calendar
        calendar.timeZone = timeZone
        calendar.locale = locale
        self.calendar = calendar
    }

    public static func current(now: Date = Date()) -> DictationsClock {
        DictationsClock(
            now: now, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent)
    }
}

// MARK: - Display state

/// A row marker (D10). Never gold: the glyph is info or attention.
public enum DictationMarker: Equatable, Sendable {
    case recovered, notTranscribed, copied, notInserted, cancelled

    public var title: String {
        switch self {
        case .recovered: "Recovered"
        case .notTranscribed: "Not transcribed"
        case .copied: "Copied"
        case .notInserted: "Not inserted"
        case .cancelled: "Cancelled"
        }
    }

    public var status: HealthStatus {
        switch self {
        case .recovered, .copied, .cancelled: .info
        case .notTranscribed, .notInserted: .attention
        }
    }
}

/// A ledger row's trailing column (DESIGN.md: the duration and the summary state on the right): a dictation's
/// length over its marker, or its fineness when no marker applies; a meeting's duration over its phase. One builder
/// for the Dictations list, Home, folders, tags and search, so the same item reads the same everywhere.
public struct DictationLedger: Equatable, Sendable {
    /// "0:12".
    public let length: String?
    public let marker: DictationMarker?
    /// "96% your words": only below 1000, only when no marker applies and fineness is shown.
    public let fineness: String?
    /// A meeting's phase: recording draws the solid gold dot; writing is the Writing motion in the row's slot.
    public let phase: MeetingPhase?

    /// An empty column, for notes.
    public init() {
        length = nil
        marker = nil
        fineness = nil
        phase = nil
    }

    /// A meeting's column: its duration ("42:10"), over its phase while it records, waits for its final transcript,
    /// or after that pass stopped.
    public init(meetingMilliseconds: Int?, phase: MeetingPhase?) {
        // "42:10" under an hour, "1:02:03" from an hour on.
        length = meetingMilliseconds.map {
            $0 < 3_600_000 ? DictationsViewState.duration($0) : TimerFormat.meeting($0 / 1_000)
        }
        marker = nil
        fineness = nil
        self.phase = phase == .done ? nil : phase
    }

    /// The phase in words, for the column and VoiceOver.
    public static func words(for phase: MeetingPhase) -> String? {
        switch phase {
        case .recording: "Recording"
        case .paused: "Paused"
        case .writing: "Writing transcript"
        case .failed: "Transcription stopped"
        case .done: nil
        }
    }

    public init(
        milliseconds: Int?, status: DictationItemStatus, outcome: DictationItemOutcome?, recovered: Bool,
        fineness: DictationFineness?, showFineness: Bool
    ) {
        length = milliseconds.map(DictationsViewState.duration)
        let marker = DictationsViewState.marker(status: status, outcome: outcome, recovered: recovered)
        self.marker = marker
        self.fineness =
            if marker == nil, showFineness, let fineness, fineness.perMille < 1000 { fineness.compactLine } else { nil }
        phase = nil
    }

    public var isEmpty: Bool { length == nil && marker == nil && fineness == nil && phase == nil }

    /// The column in words, for one-line forms and VoiceOver: the length, then the marker, fineness or phase.
    public var words: [String] {
        [length, marker?.title, fineness, phase.flatMap(Self.words(for:))].compactMap { $0 }
    }
}

/// One row menu entry, built from the same rules as the detail controls.
public enum DictationMenuItem: Equatable, Sendable {
    case copy
    case play
    case transcribe
    /// One engine is a plain "Retry with <name>"; more are a "Retry" submenu.
    case retry([DictationEngineOption])
    case toggleAIEdit(undone: Bool)
    /// Correct… (⌘E): opens the detail with its sheet (add-personalization D11).
    case correct
    /// Remove Halo's Title, with Undo; only on a row that shows one (add-notes-ai D17).
    case removeTitle
    /// Move to Trash: never asks, Undo puts it back (add-trash-everywhere D2, D9).
    case delete
    /// Delete Immediately…: asks in the main window, then erases it (add-trash-everywhere D5).
    case deleteImmediately

    public var title: String {
        switch self {
        case .copy: "Copy"
        case .play: "Play"
        case .transcribe: "Transcribe"
        case .retry(let engines): engines.count == 1 ? "Retry with \(engines[0].name)" : "Retry"
        case .toggleAIEdit(let undone): DictationsCopy.aiEditTitle(undone: undone)
        case .correct: DictationsCopy.correct
        case .removeTitle: DictationsCopy.removeWrittenTitle
        case .delete: DictationsCopy.moveToTrash
        case .deleteImmediately: DictationsCopy.deleteImmediately
        }
    }
}

public struct DictationRowState: Equatable, Sendable, Identifiable {
    public let id: String
    let fieldGroupID: UUID?
    public let createdAt: Date
    /// One line; newlines folded to spaces. "Audio only" when there is no text yet.
    public let preview: String
    public let hasText: Bool
    public let time: String
    public let app: String?
    /// The short title Halo wrote (add-notes-ai D17); nil leaves the words as the row's first line.
    public let writtenTitle: String?
    /// The trailing column: the length over the marker or the fineness.
    public let ledger: DictationLedger
    public let transcribing: Bool
    public let accessibilityLabel: String
    public let menu: [DictationMenuItem]

    /// The row's first line: Halo's title when it wrote one, else the item's own words.
    public var title: String { writtenTitle ?? preview }

    /// The line under it: the app, and the words after it once a title stands on the first line (D17).
    public var caption: String? {
        guard writtenTitle != nil, hasText else { return app }
        return [app, preview].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    /// "0:12".
    public var duration: String? { ledger.length }
    public var marker: DictationMarker? { ledger.marker }
    /// "96% your words", only below 1000, only when no marker applies and fineness is shown.
    public var compactFineness: String? { ledger.fineness }
}

public struct DictationDaySection: Equatable, Sendable, Identifiable {
    public var id: String { title }
    /// "Today", "Yesterday", or the localized weekday and date ("Thursday 3 December").
    public let title: String
    /// The library ledger's day header (add-library-views D5): "Today", "Yesterday" or the weekday.
    public let header: String
    /// The short date on the header's trailing edge, set in Martian Mono ("Thu, Dec 3").
    public let date: String
    public let rows: [DictationRowState]

    struct FieldGroupPosition: Equatable {
        let ordinal: Int
        let count: Int

        func accessibilityLabel(for row: DictationRowState) -> String {
            "\(row.accessibilityLabel), same text box, \(ordinal) of \(count)"
        }
    }

    /// Count each contiguous run in the visible day once. Singletons keep their original presentation.
    var fieldGroupPositions: [FieldGroupPosition?] {
        var positions = [FieldGroupPosition?](repeating: nil, count: rows.count)
        var start = 0
        while start < rows.count {
            var end = start + 1
            if let group = rows[start].fieldGroupID {
                while end < rows.count && rows[end].fieldGroupID == group { end += 1 }
                if end - start > 1 {
                    for index in start..<end {
                        positions[index] = FieldGroupPosition(ordinal: index - start + 1, count: end - start)
                    }
                }
            }
            start = end
        }
        return positions
    }
}

/// Play or pause, labelled as a verb (D10), with the position in Martian Mono.
public struct DictationPlayState: Equatable, Sendable {
    public let isPlaying: Bool
    /// "Play dictation" or "Pause dictation".
    public let label: String
    /// "0:04 / 0:12".
    public let position: String
    /// "4 seconds of 12".
    public let accessibilityValue: String
}

/// Restore Previous Transcript (D9).
public struct DictationRestoreState: Equatable, Sendable {
    public let title: String
    /// Names the previous engine.
    public let help: String
}

/// One live replacement drawn in the reading text (add-personalization D10): a 1 pt dotted underline in `ink-3`
/// over its words, a popover, and a row of the Changes list. Never gold.
public struct DictationReplacementMarker: Equatable, Sendable, Identifiable {
    public var id: Int { ordinal }
    public let ordinal: Int
    /// The marked words in the shown text, in UTF-16 units (the reading `NSTextView`'s ranges).
    public let range: NSRange
    /// "Halo wrote “kubectl” for “cube cuttle”, from your dictionary."
    public let sentence: String
    /// For a snippet whose `{clipboard}` was empty.
    public let clipboardLine: String?
    /// True for a name on screen that is not in the dictionary yet.
    public let addToDictionary: Bool
    /// The words Add to Dictionary adds.
    public let term: String
    /// What Undo does for this replacement: "Undo here and stop this replacement. …".
    public let undoLine: String
    /// The Changes row: "cube cuttle → kubectl, from your dictionary".
    public let row: String
    /// VoiceOver: "kubectl, replaced, cube cuttle".
    public let accessibilityLabel: String
    /// The underline's color: always `ink-3`.
    public let color: ColorToken
}

public struct DictationDetailState: Equatable, Sendable {
    public let id: String
    /// The day alone, on one line: "Thursday 3 December".
    public let title: String
    /// The time, in Martian Mono before the subtitle: "14:02".
    public let time: String
    /// "Notes · 0:12 · English".
    public let subtitle: String
    /// "Copied to the clipboard", "Recovered after Halo quit unexpectedly", or nil for a clean insertion.
    public let outcomeLine: String?
    public let shownText: String
    /// "on this Mac · Parakeet Ultra · 0.21 s · 14:02"; nil when not transcribed.
    public let hallmark: String?
    public let finenessLine: String?
    /// The popover's lines: "fineness 962" and, when no cleanup ran, "No cleanup ran".
    public let finenessPopover: [String]?
    public let finenessAccessibilityValue: String?
    public let play: DictationPlayState?
    /// Nil when no other engine can serve this dictation (D9).
    public let retry: [DictationEngineOption]?
    /// "Transcribe" for an untranscribed item with readable audio.
    public let transcribe: String?
    public let copy: Bool
    /// The accessible name of the copy control.
    public let copyTitle: String
    /// False while a transcription runs: Retry, Transcribe, Restore and Delete stay in place, dimmed, so focus
    /// does not jump.
    public let actionsEnabled: Bool
    /// "Undo AI Edit" or "Redo AI Edit"; nil when cleaned equals raw (D7).
    public let undoAIEdit: String?
    public let restorePrevious: DictationRestoreState?
    /// "Transcribing" while a retry or recovery pass runs.
    public let progress: String?
    /// "Couldn't transcribe with Parakeet TDT v2. The text is unchanged.", or a failed delete.
    public let failureLine: String?
    public let notices: [String]
    /// Live replacements found in the shown text, in text order; empty in the Undo AI Edit view (D23).
    public let markers: [DictationReplacementMarker]
    /// "1 change", "3 changes"; nil without markers.
    public let changesTitle: String?
    /// Undo All, offered for two or more changes.
    public let undoAll: Bool
    /// Correct… (⌘E) is offered for a transcribed dictation with text.
    public let correct: Bool
    /// "Halo will write “kubectl” for “cube cuttle”." or "Halo learned 2 spellings.", with Undo (D11).
    public let learnedLine: String?
    /// One line per learned spelling, for the popover of a line that names more than one.
    public let learnedPairs: [String]
    /// "Retry replaces your corrected text." while a Retry waits for the answer.
    public let retryConfirmation: String?
    /// Correct… was chosen from a menu: the detail opens its sheet and says so with `correctOpened`.
    public var opensCorrect = false
    /// The transcript player row between the header and the text (add-transcript-player D11); nil without audio.
    public var player: TranscriptPlayerState?
    /// The short title Halo wrote, over the words (add-notes-ai D17); nil leaves the day as the heading.
    public var writtenTitle: String?
    /// "Title written on this Mac", under Halo's title; nil when no title stands.
    public var writtenTitleNote: String? { writtenTitle == nil ? nil : DictationsCopy.titleWrittenHere }

    /// The header's heading: Halo's title when it wrote one, else the day.
    public var heading: String { writtenTitle ?? title }

    /// The meta line under the heading: the day joins it once Halo's title is the heading.
    public var headingMeta: String {
        [writtenTitle == nil ? nil : title, subtitle.isEmpty ? nil : subtitle].compactMap { $0 }
            .joined(separator: " \u{00B7} ")
    }

    /// The retry control's title: "Retry with <name>" for one engine, "Retry" for a menu.
    public var retryTitle: String? {
        guard let retry, !retry.isEmpty else { return nil }
        return DictationMenuItem.retry(retry).title
    }
}

/// What the section shows instead of, or above, the list.
public enum DictationsEmptyKind: Equatable, Sendable {
    case none
    /// A nil chord means VoiceOver uses the selected shortcut. A nil keep window means Forever.
    case empty(chord: String?, windowWords: String?)
    case historyOff
    /// The list shows, under `DictationsCopy.historyOffLine`.
    case historyOffWithRecovered
    case libraryLocked
    case libraryOutOfSpace
    case loading
    /// The list could not be read: why, with Try Again, as the library says it (add-library-views D20).
    case unavailable

    /// Try Again opens the library again when it is not open (QA RES-1), or reads the list again when the library
    /// is open but the list could not be read (QA F12).
    public enum Action: Equatable, Sendable { case openPrivacySettings, openDictationSettings, tryAgain }

    public var title: String? {
        switch self {
        case .empty: "No dictations yet"
        case .historyOff: "History is off"
        case .libraryLocked, .unavailable: EmptyStateCopy.unavailableTitle
        case .libraryOutOfSpace: EmptyStateCopy.outOfSpaceTitle
        case .none, .historyOffWithRecovered, .loading: nil
        }
    }

    public var sentence: String? {
        switch self {
        case .empty(let chord, let window):
            let kept =
                window.map { "Each dictation is kept here, encrypted, for \($0)." }
                ?? "Each dictation is kept here, encrypted, until you delete it."
            if let chord { return "Hold \(chord) in any app and speak. \(kept)" }
            return "VoiceOver uses Control and Option. Choose another dictation key in Settings. \(kept)"
        case .historyOff: return "Halo doesn't keep dictations. Turn history on in Settings \u{203A} Privacy."
        case .libraryLocked:
            return "Your dictations are still on this Mac. New dictations aren't kept until it opens."
        case .libraryOutOfSpace:
            return "Your dictations are still on this Mac. \(EmptyStateCopy.outOfSpaceAdvice)"
        case .historyOffWithRecovered: return DictationsCopy.historyOffLine
        case .unavailable: return "Your dictations are still on this Mac."
        case .none, .loading: return nil
        }
    }

    public var action: Action? {
        switch self {
        case .empty(chord: nil, windowWords: _): .openDictationSettings
        case .empty, .historyOff, .historyOffWithRecovered: .openPrivacySettings
        case .libraryLocked, .libraryOutOfSpace, .unavailable: .tryAgain
        case .none, .loading: nil
        }
    }

    public var actionTitle: String? {
        switch action {
        case .openPrivacySettings: "Open Privacy Settings"
        case .openDictationSettings: "Open Dictation Settings"
        case .tryAgain: EmptyStateCopy.Action.tryAgain.title
        case nil: nil
        }
    }

    /// True when the rows are shown.
    public var showsList: Bool {
        switch self {
        case .none, .historyOffWithRecovered: true
        default: false
        }
    }

    /// True when there is no list to show at all (no dictations, history off, or the library locked): the state
    /// takes the whole content area instead of a narrow list column beside an empty detail.
    public var fillsSection: Bool {
        switch self {
        case .empty, .historyOff, .libraryLocked, .libraryOutOfSpace, .unavailable: true
        default: false
        }
    }
}

/// Every fixed string of the section, in one place (D5, D9, D10).
public enum DictationsCopy {
    public static let historyOffLine = "History is off. These dictations are kept for 24 hours."
    public static let untranscribed = "Not transcribed yet. The audio is safe."
    public static let audioUnreadable = "Audio can't be read."
    public static let transcribing = "Transcribing"
    public static let restorePrevious = "Restore Previous Transcript"
    public static let pasteLastFollows = "Paste Last Transcript now pastes this text."
    public static let noCleanup = "No cleanup ran"
    /// Under Halo's own title in the detail (add-notes-ai D17), so a written title is never taken for a typed
    /// one.
    public static let titleWrittenHere = "Title written on this Mac"
    public static let removeWrittenTitle = "Remove Halo's Title"
    public static let audioOnly = "Audio only"
    public static let moveToTrash = "Move to Trash"
    public static let deleteImmediately = "Delete Immediately\u{2026}"
    public static let playLabel = "Play dictation"
    public static let pauseLabel = "Pause dictation"
    public static let textLabel = "Dictation text"
    public static let copy = "Copy"
    public static let copied = "Copied"
    public static let confirmationDuration: Duration = .seconds(2)
    public static let deleteCleanupIncomplete = "Removed from Dictations, but Halo couldn't finish erasing the data."
    public static let transcribed = "Transcribed"
    public static let correct = "Correct\u{2026}"
    public static let correctTitle = "Correct Dictation"
    /// The Correct… button's tooltip, with its chord.
    public static let correctHelp = "Correct Dictation (\u{2318}E)"
    public static let correctSave = "Save"
    public static let cancel = "Cancel"
    public static let undo = "Undo"
    public static let undoAll = "Undo All"
    public static let addToDictionary = "Add to Dictionary"
    /// What a replacement's Undo does, by kind (D10): a snippet is not stopped, the other kinds are until the user
    /// states the pair in Settings › Dictionary; Paste Last Transcript follows only the last dictation.
    public static func replacementUndoLine(
        kind: DictationReplacementKind, original: String, replacement: String, isLastTranscript: Bool
    ) -> String {
        let shown = short(replacement)
        let what =
            switch kind {
            case .snippet: "Undo here. The snippet still expands next time."
            case .exact:
                "Undo here and stop this replacement. To turn it back on, save \u{201C}\(shown)\u{201D} in "
                    + "Settings \u{203A} Dictionary."
            case .ctc, .alias, .fuzzy:
                "Undo here and stop this replacement. To turn it back on, add \u{201C}\(short(original))\u{201D} "
                    + "under Sounds like for \u{201C}\(shown)\u{201D} in Settings \u{203A} Dictionary."
            }
        let stays =
            isLastTranscript
            ? "The text you inserted stays as it is; Paste Last Transcript gets your words."
            : "The text you inserted stays as it is."
        return "\(what) \(stays)"
    }
    public static let clipboardMissing =
        "The clipboard was not available, so \u{201C}{clipboard}\u{201D} was left empty."
    /// Under the Correct… editor: what saving teaches Halo.
    public static let correctCaption =
        "With Learn from my corrections on, Halo learns the names and words you fix here."
    public static let correctedByYou = "Corrected by you. Use Correct\u{2026} to change it again."
    public static let retryReplacesCorrection = "Retry replaces your corrected text."
    public static let retry = "Retry"

    /// "1 change", "2 changes".
    public static func changes(_ count: Int) -> String { count == 1 ? "1 change" : "\(count) changes" }

    /// "Halo will write “kubectl” for “cube cuttle”."
    public static func willWrite(_ pair: DictationLearnedPair) -> String {
        "Halo will write \u{201C}\(pair.right)\u{201D} for \u{201C}\(pair.wrong)\u{201D}."
    }

    /// The learned line under the text (D11).
    public static func learnedLine(_ pairs: [DictationLearnedPair]) -> String? {
        switch pairs.count {
        case 0: nil
        case 1: willWrite(pairs[0])
        default: "Halo learned \(pairs.count) spellings."
        }
    }

    /// Where a replacement came from, as the popover and the Changes row say it (D10).
    public static func sourceLine(_ input: DictationReplacementInput) -> String {
        switch (input.kind, input.source) {
        case (.ctc, _): "recognized from your dictionary"
        case (.snippet, _), (_, .snippet): "the snippet \u{201C}\(short(input.original))\u{201D}"
        case (_, .screen): "a name on screen"
        case (_, .learned): "a word Halo learned"
        case (_, .dictionary): "from your dictionary"
        }
    }

    /// One line of at most 60 characters, so a long snippet expansion does not fill the popover or the row.
    static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 60 ? String(line.prefix(59)) + "\u{2026}" : line
    }

    public static func aiEditTitle(undone: Bool) -> String { undone ? "Redo AI Edit" : "Undo AI Edit" }

    public static func audioDeleted(_ audio: DictationAudio) -> String? {
        switch audio {
        case .deleted: "Audio deleted. The text stays."
        case .available, .unreadable: nil
        }
    }

    public static func retryFailed(engine: String) -> String {
        "Couldn't transcribe with \(engine). The text is unchanged."
    }

    public static func outcomeLine(_ outcome: DictationItemOutcome?, recovered: Bool) -> String? {
        if recovered { return "Recovered after Halo quit unexpectedly" }
        switch outcome {
        case .copied: return "Copied to the clipboard"
        case .held: return "Held for Paste Last"
        case .cancelled: return "Cancelled; kept for Paste Last"
        case .inserted, .insertedUnverified, .failed, .recovered, nil: return nil
        }
    }
}

/// The Dictations section, ready to draw: rows grouped by day, the selected detail and the empty kind.
public struct DictationsViewState: Equatable, Sendable {
    public var sections: [DictationDaySection]
    public var selection: String?
    public var detail: DictationDetailState?
    public var emptyKind: DictationsEmptyKind
    public var showFineness: Bool
    public var copiedID: String?
    public var copiedIDs: Set<String>

    /// Row ids in display order, for the keyboard.
    public var orderedIDs: [String] { sections.flatMap { $0.rows.map(\.id) } }

    /// How many rows the list shows.
    public var rowCount: Int { sections.reduce(0) { $0 + $1.rows.count } }

    /// The rows inside `range`, the window's Lens range (add-library-views D5): a day left with no row drops out,
    /// and a selection outside the range clears with its detail. Nil keeps every row.
    public func within(_ range: DateInterval?) -> DictationsViewState {
        guard let range else { return self }
        var result = self
        result.sections = sections.compactMap { section in
            let rows = section.rows.filter { range.start <= $0.createdAt && $0.createdAt < range.end }
            guard !rows.isEmpty else { return nil }
            return DictationDaySection(title: section.title, header: section.header, date: section.date, rows: rows)
        }
        if let selection, !result.orderedIDs.contains(selection) {
            result.selection = nil
            result.detail = nil
        }
        return result
    }

    public init(
        sections: [DictationDaySection] = [], selection: String? = nil,
        detail: DictationDetailState? = nil, emptyKind: DictationsEmptyKind = .none, showFineness: Bool = true,
        copiedID: String? = nil, copiedIDs: Set<String> = []
    ) {
        self.sections = sections
        self.selection = selection
        self.detail = detail
        self.emptyKind = emptyKind
        self.showFineness = showFineness
        self.copiedID = copiedID
        self.copiedIDs = copiedIDs
    }

    /// Builds the section from plain inputs. `chord` and `keepWindow` word the empty state. Search is the library's,
    /// whose results replace this root while a query is active (add-library-views D18).
    public static func build(
        rows: [DictationRowInput], selection: String?, detail: DictationDetailInput?,
        availability: DictationsAvailability = .ready, chord: String? = "Fn", keepWindow: String? = "30 days",
        showFineness: Bool = true, clock: DictationsClock, copiedID: String? = nil, copiedIDs: Set<String> = []
    ) -> DictationsViewState {
        let emptyKind: DictationsEmptyKind
        switch availability {
        case .libraryLocked: emptyKind = .libraryLocked
        case .libraryOutOfSpace: emptyKind = .libraryOutOfSpace
        case .unavailable: emptyKind = .unavailable
        case .loading: emptyKind = .loading
        case .historyOff where rows.isEmpty: emptyKind = .historyOff
        case .ready where rows.isEmpty: emptyKind = .empty(chord: chord, windowWords: keepWindow)
        case .historyOff: emptyKind = .historyOffWithRecovered
        case .ready: emptyKind = .none
        }
        let sections = emptyKind.showsList ? group(rows, showFineness: showFineness, clock: clock) : []
        let shown = selection.flatMap { id in rows.contains { $0.id == id } ? id : nil }
        let detailState =
            emptyKind.showsList
            ? detail.flatMap { $0.id == shown ? Self.detail($0, showFineness: showFineness, clock: clock) : nil } : nil
        return DictationsViewState(
            sections: sections, selection: shown, detail: detailState, emptyKind: emptyKind,
            showFineness: showFineness, copiedID: copiedID, copiedIDs: copiedIDs)
    }

    /// The id after (or before) the selection in display order; the first row when nothing is selected.
    public func neighbor(of id: String?, offset: Int) -> String? {
        let ids = orderedIDs
        guard !ids.isEmpty else { return nil }
        guard let id, let index = ids.firstIndex(of: id) else { return ids.first }
        return ids[min(max(index + offset, 0), ids.count - 1)]
    }

    // MARK: Rows

    static func group(_ rows: [DictationRowInput], showFineness: Bool, clock: DictationsClock) -> [DictationDaySection]
    {
        let sorted = rows.sorted { lhs, rhs in
            lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id > rhs.id
        }
        var sections: [DictationDaySection] = []
        var currentDay: Date?
        var bucket: [DictationRowState] = []
        func flush() {
            guard let day = currentDay, !bucket.isEmpty else { return }
            sections.append(
                DictationDaySection(
                    title: dayTitle(day, clock: clock),
                    header: LibraryFormat.dayHeader(day, calendar: clock.calendar, now: clock.now),
                    date: LibraryFormat.headerDate(day, calendar: clock.calendar, now: clock.now), rows: bucket))
            bucket = []
        }
        for row in sorted {
            let day = clock.calendar.startOfDay(for: row.createdAt)
            if day != currentDay {
                flush()
                currentDay = day
            }
            bucket.append(Self.row(row, showFineness: showFineness, clock: clock))
        }
        flush()
        return sections
    }

    static func row(_ input: DictationRowInput, showFineness: Bool, clock: DictationsClock) -> DictationRowState {
        let ledger = DictationLedger(
            milliseconds: input.audioMilliseconds, status: input.status, outcome: input.outcome,
            recovered: input.recovered, fineness: input.fineness, showFineness: showFineness)
        let marker = ledger.marker
        let compact = ledger.fineness
        let hasText = !input.preview.isEmpty
        let preview = hasText ? oneLine(input.preview) : DictationsCopy.audioOnly
        let time = Self.time(input.createdAt, clock: clock)
        // A title Halo wrote only shows over words that are there to read.
        let written = hasText ? input.writtenTitle.flatMap { $0.isEmpty ? nil : $0 } : nil
        var spoken = [time]
        if let written { spoken.append(written) }
        if let app = input.appName, !app.isEmpty { spoken.append(app) }
        if let ms = input.audioMilliseconds { spoken.append(Self.spokenDuration(ms)) }
        if let marker { spoken.append(marker.title) }
        if let compact { spoken.append(compact) }
        if input.transcribing { spoken.append(DictationsCopy.transcribing) }
        spoken.append(preview)
        var menu: [DictationMenuItem] = []
        if hasText { menu.append(.copy) }
        if input.canPlay { menu.append(.play) }
        if !input.transcribing {
            if input.status == .untranscribed, input.canPlay {
                menu.append(.transcribe)
            } else if input.status == .done, input.canPlay, !input.retryEngines.isEmpty {
                menu.append(.retry(input.retryEngines))
            }
        }
        if let undone = input.aiEditUndone, input.status == .done { menu.append(.toggleAIEdit(undone: undone)) }
        if input.status == .done, hasText, !input.transcribing { menu.append(.correct) }
        if written != nil { menu.append(.removeTitle) }
        if !input.transcribing { menu.append(contentsOf: [.delete, .deleteImmediately]) }
        return DictationRowState(
            id: input.id, fieldGroupID: input.fieldGroupID, createdAt: input.createdAt, preview: preview,
            hasText: hasText, time: time,
            app: input.appName.flatMap { $0.isEmpty ? nil : $0 }, writtenTitle: written, ledger: ledger,
            transcribing: input.transcribing,
            accessibilityLabel: spoken.joined(separator: ", "),
            menu: menu)
    }

    static func marker(status: DictationItemStatus, outcome: DictationItemOutcome?, recovered: Bool) -> DictationMarker?
    {
        if recovered || outcome == .recovered { return .recovered }
        if status == .untranscribed { return .notTranscribed }
        switch outcome {
        case .copied: return .copied
        case .held: return .notInserted
        case .cancelled: return .cancelled
        case .inserted, .insertedUnverified, .failed, .recovered, nil: return nil
        }
    }

    // MARK: Detail

    static func detail(_ input: DictationDetailInput, showFineness: Bool, clock: DictationsClock)
        -> DictationDetailState
    {
        let time = Self.time(input.createdAt, clock: clock)
        let title = dayTitle(input.createdAt, clock: clock, relative: false)
        var subtitle: [String] = []
        if let app = input.appName, !app.isEmpty { subtitle.append(app) }
        if let ms = input.audioMilliseconds { subtitle.append(Self.duration(ms)) }
        if let language = input.language, !language.isEmpty { subtitle.append(language) }
        let done = input.status == .done
        let running = input.transcription == .running
        let readable = input.audio == .available
        let hallmark: String? =
            done
            ? (["on this Mac", input.engine, input.decodeMilliseconds.map(Self.seconds), time] as [String?])
                .compactMap { $0 }.joined(separator: " \u{00B7} ")
            : nil
        let fineness = done && showFineness ? input.fineness : nil
        let popover = fineness.map { [$0.popover] + (input.cleanupRan ? [] : [DictationsCopy.noCleanup]) }
        let play: DictationPlayState? = readable ? Self.play(input) : nil
        let retry: [DictationEngineOption]? = done && readable && !input.retryEngines.isEmpty ? input.retryEngines : nil
        let transcribe: String? = !done && readable ? "Transcribe" : nil
        let differs = input.cleanedText != input.rawText
        let undo: String? =
            done && differs && input.correctedText == nil ? DictationsCopy.aiEditTitle(undone: input.aiEditUndone) : nil
        let restore: DictationRestoreState? =
            done
            ? input.previousEngine.map {
                DictationRestoreState(
                    title: DictationsCopy.restorePrevious, help: "Brings back the \($0) transcript.")
            } : nil
        let failure: String? =
            if case .failed(let engine) = input.transcription {
                DictationsCopy.retryFailed(engine: engine)
            } else {
                nil
            }
        var notices: [String] = []
        if input.audio == .unreadable {
            notices.append(DictationsCopy.audioUnreadable)
        } else {
            if !done { notices.append(DictationsCopy.untranscribed) }
            if let deleted = DictationsCopy.audioDeleted(input.audio) {
                notices.append(deleted)
            }
        }
        let corrected = input.correctedText != nil
        if done, differs, input.aiEditUndone, !corrected, input.isLastTranscript {
            notices.append(DictationsCopy.pasteLastFollows)
        }
        // A correction replaces Undo AI Edit, which cannot act on it, with a line that says so (D23).
        if done, corrected { notices.append(DictationsCopy.correctedByYou) }
        // Markers follow the text their occurrences were counted on: the cleaned or the corrected text (D23).
        let markers = done && (corrected || !input.aiEditUndone) ? Self.markers(input) : []
        return DictationDetailState(
            id: input.id, title: title, time: time, subtitle: subtitle.joined(separator: " \u{00B7} "),
            outcomeLine: DictationsCopy.outcomeLine(input.outcome, recovered: input.recovered),
            shownText: done ? input.shownText : "", hallmark: hallmark, finenessLine: fineness?.line,
            finenessPopover: popover,
            finenessAccessibilityValue: fineness.map(\.popover), play: play, retry: retry,
            transcribe: transcribe, copy: done && !input.shownText.isEmpty,
            copyTitle: input.copied ? DictationsCopy.copied : DictationsCopy.copy,
            actionsEnabled: !running, undoAIEdit: undo,
            restorePrevious: restore, progress: running ? DictationsCopy.transcribing : nil, failureLine: failure,
            notices: notices, markers: markers,
            changesTitle: markers.isEmpty ? nil : DictationsCopy.changes(markers.count), undoAll: markers.count >= 2,
            correct: done && !input.shownText.isEmpty,
            learnedLine: done ? DictationsCopy.learnedLine(input.learned) : nil,
            learnedPairs: input.learned.count > 1 ? input.learned.map(DictationsCopy.willWrite) : [],
            retryConfirmation: input.confirmingRetry && corrected ? DictationsCopy.retryReplacesCorrection : nil,
            opensCorrect: input.opensCorrect && done && !input.shownText.isEmpty,
            player: readable ? input.player : nil,
            writtenTitle: done && !input.shownText.isEmpty
                ? input.writtenTitle.flatMap { $0.isEmpty ? nil : $0 } : nil)
    }

    /// Each live replacement found in the shown text by its occurrence, in text order; a replacement whose words are
    /// gone (a correction removed them) is not drawn.
    static func markers(_ input: DictationDetailInput) -> [DictationReplacementMarker] {
        let text = input.shownText
        return input.replacements.filter { !$0.undone }.compactMap { item -> DictationReplacementMarker? in
            guard let range = occurrence(item.occurrence, of: item.replacement, in: text) else { return nil }
            let source = DictationsCopy.sourceLine(item)
            let shown = DictationsCopy.short(item.replacement)
            let original = DictationsCopy.short(item.original)
            return DictationReplacementMarker(
                ordinal: item.ordinal, range: NSRange(range, in: text),
                sentence: "Halo wrote \u{201C}\(shown)\u{201D} for \u{201C}\(original)\u{201D}, \(source).",
                clipboardLine: item.clipboardMissing ? DictationsCopy.clipboardMissing : nil,
                addToDictionary: item.canAddToDictionary, term: item.replacement,
                undoLine: DictationsCopy.replacementUndoLine(
                    kind: item.kind, original: item.original, replacement: item.replacement,
                    isLastTranscript: input.isLastTranscript),
                row: "\(original) \u{2192} \(shown), \(source)",
                accessibilityLabel: "\(shown), replaced, \(original)", color: HaloTokens.Color.ink3)
        }.sorted { $0.range.location < $1.range.location }
    }

    /// The `occurrence`-th non-overlapping literal match of `target`, counted as the library counts them.
    public static func occurrence(_ occurrence: Int, of target: String, in text: String) -> Range<String.Index>? {
        guard !target.isEmpty, occurrence >= 0 else { return nil }
        var start = text.startIndex
        var seen = 0
        while let range = text.range(of: target, range: start..<text.endIndex) {
            if seen == occurrence { return range }
            seen += 1
            start = range.upperBound
        }
        return nil
    }

    static func play(_ input: DictationDetailInput) -> DictationPlayState {
        let total = Double(input.audioMilliseconds ?? 0) / 1000
        let position = min(max(input.playbackPosition, 0), max(total, 0))
        let positionText = "\(clockText(position)) / \(clockText(total))"
        let spoken = "\(Int(position.rounded(.down))) seconds of \(Int(total.rounded()))"
        return DictationPlayState(
            isPlaying: input.isPlaying, label: input.isPlaying ? DictationsCopy.pauseLabel : DictationsCopy.playLabel,
            position: positionText, accessibilityValue: spoken)
    }

    // MARK: Formatting

    /// "Today", "Yesterday", or the `EEEEdMMMM` form in the clock's locale.
    static func dayTitle(_ date: Date, clock: DictationsClock, relative: Bool = true) -> String {
        if relative {
            let day = clock.calendar.startOfDay(for: date)
            let today = clock.calendar.startOfDay(for: clock.now)
            if day == today { return "Today" }
            if let yesterday = clock.calendar.date(byAdding: .day, value: -1, to: today), day == yesterday {
                return "Yesterday"
            }
        }
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: clock.locale, calendar: clock.calendar)
            .weekday(.wide).day(.defaultDigits).month(.wide)
        style.timeZone = clock.timeZone
        return date.formatted(style)
    }

    /// The library's time ("14:02", "2:02 PM"), so the Dictations list, Home and the detail agree
    /// (`LibraryFormat.time`).
    static func time(_ date: Date, clock: DictationsClock) -> String {
        LibraryFormat.time(date, calendar: clock.calendar)
    }

    /// "0:12", "12:04".
    public static func duration(_ milliseconds: Int) -> String {
        clockText(Double(milliseconds) / 1000)
    }

    static func clockText(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    /// "12 seconds", "1 minute 5 seconds".
    public static func spokenDuration(_ milliseconds: Int) -> String {
        let whole = max(0, Int((Double(milliseconds) / 1000).rounded()))
        let minutes = whole / 60
        let seconds = whole % 60
        func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        if minutes == 0 { return unit(seconds, "second") }
        return seconds == 0 ? unit(minutes, "minute") : "\(unit(minutes, "minute")) \(unit(seconds, "second"))"
    }

    /// "0.21 s", always with a period and two decimals.
    static func seconds(_ milliseconds: Int) -> String {
        String(format: "%.2f s", Double(milliseconds) / 1000)
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

// MARK: - Actions and keyboard

/// The section's actions. Every closure runs on the main actor; row menu actions name their row.
public struct DictationsActions: Sendable {
    public var select: @MainActor @Sendable (String?) -> Void
    /// Opens a dictation's detail: the main window pushes it onto its navigation stack (add-library-views D3, D18).
    public var open: @MainActor @Sendable (String) -> Void
    public var play: @MainActor @Sendable (String) -> Void
    public var pause: @MainActor @Sendable () -> Void
    /// Row id and engine id.
    public var retry: @MainActor @Sendable (String, String) -> Void
    public var transcribe: @MainActor @Sendable (String) -> Void
    public var copy: @MainActor @Sendable (String) -> Void
    /// Move to Trash (add-trash-everywhere D2).
    public var delete: @MainActor @Sendable (String) -> Void
    /// Delete Immediately…: the main window confirms, then erases (add-trash-everywhere D5).
    public var deleteImmediately: @MainActor @Sendable (String) -> Void
    public var toggleAIEdit: @MainActor @Sendable (String) -> Void
    public var restorePrevious: @MainActor @Sendable (String) -> Void
    public var openPrivacySettings: @MainActor @Sendable () -> Void
    public var openDictationSettings: @MainActor @Sendable () -> Void
    /// Opens the library again after it failed to open (QA RES-1), or reads the list again after it could not be
    /// read (QA F12).
    public var tryAgain: @MainActor @Sendable () -> Void
    /// Dictation id and the replacement's ordinal (add-personalization D10).
    public var undoReplacement: @MainActor @Sendable (String, Int) -> Void
    public var undoAllReplacements: @MainActor @Sendable (String) -> Void
    /// Dictation id and the name on screen to add.
    public var addToDictionary: @MainActor @Sendable (String, String) -> Void
    /// Dictation id and the corrected text (D11).
    public var correct: @MainActor @Sendable (String, String) -> Void
    /// Undoes what the last Correct… taught Halo.
    public var undoLearned: @MainActor @Sendable () -> Void
    /// The answer to "Retry replaces your corrected text.": true retries, false cancels (D23).
    public var confirmRetry: @MainActor @Sendable (Bool) -> Void
    /// Correct… from a menu (the row menu, Edit › Correct Dictation…): opens the detail with its sheet.
    public var requestCorrect: @MainActor @Sendable (String) -> Void
    /// The detail opened the sheet a menu asked for.
    public var correctOpened: @MainActor @Sendable () -> Void
    /// Dictation id and the selected words, for Memory (add-agent-memory D4). Nil hides Remember….
    public var remember: (@MainActor @Sendable (String, String) -> Void)?
    /// Remove Halo's Title for this dictation, with Undo (add-notes-ai D17).
    public var removeWrittenTitle: @MainActor @Sendable (String) -> Void = { _ in }
    /// The transcript player's actions (add-transcript-player D11).
    public var player = TranscriptPlayerActions()
    /// The app's player, read by the player row once per frame while playing.
    public var playbackSource: @MainActor @Sendable () -> (any TranscriptPlaybackSource)? = { nil }

    public init(
        select: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
        open: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        play: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        pause: @escaping @MainActor @Sendable () -> Void = {},
        retry: @escaping @MainActor @Sendable (String, String) -> Void = { _, _ in },
        transcribe: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        copy: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        delete: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        deleteImmediately: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        toggleAIEdit: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        restorePrevious: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        openPrivacySettings: @escaping @MainActor @Sendable () -> Void = {},
        openDictationSettings: @escaping @MainActor @Sendable () -> Void = {},
        tryAgain: @escaping @MainActor @Sendable () -> Void = {},
        undoReplacement: @escaping @MainActor @Sendable (String, Int) -> Void = { _, _ in },
        undoAllReplacements: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        addToDictionary: @escaping @MainActor @Sendable (String, String) -> Void = { _, _ in },
        correct: @escaping @MainActor @Sendable (String, String) -> Void = { _, _ in },
        undoLearned: @escaping @MainActor @Sendable () -> Void = {},
        confirmRetry: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        requestCorrect: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        correctOpened: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.select = select
        self.open = open
        self.play = play
        self.pause = pause
        self.retry = retry
        self.transcribe = transcribe
        self.copy = copy
        self.delete = delete
        self.deleteImmediately = deleteImmediately
        self.toggleAIEdit = toggleAIEdit
        self.restorePrevious = restorePrevious
        self.openPrivacySettings = openPrivacySettings
        self.openDictationSettings = openDictationSettings
        self.tryAgain = tryAgain
        self.undoReplacement = undoReplacement
        self.undoAllReplacements = undoAllReplacements
        self.addToDictionary = addToDictionary
        self.correct = correct
        self.undoLearned = undoLearned
        self.confirmRetry = confirmRetry
        self.requestCorrect = requestCorrect
        self.correctOpened = correctOpened
    }
}

/// The keyboard map (D10): ↑ and ↓ move, Return opens the detail (the main window's Open, add-library-views D18), ⌘C
/// copies, Space plays or pauses, Delete moves to Trash with no question (Undo puts it back), ⌘F searches. These act while the list has focus. In the detail, Space and Return press the focused control as macOS does
/// (Return on the fineness line opens its popover); in the reading text, Space pages and ⌘C copies the text view's
/// own selection, as `NSTextView` does.
public enum DictationsKeyCommand: Equatable, Sendable {
    case selectPrevious, selectNext, open, copy, playPause, moveToTrash, search

    public enum Key: Equatable, Sendable {
        case up, down, returnKey, space, delete, commandC, commandF
    }

    public enum Focus: Equatable, Sendable {
        case list, readingText, searchField
    }

    public static func action(for key: Key, focus: Focus) -> DictationsKeyCommand? {
        if key == .commandF { return .search }
        switch focus {
        case .list:
            switch key {
            case .up: return .selectPrevious
            case .down: return .selectNext
            case .returnKey: return .open
            case .commandC: return .copy
            case .space: return .playPause
            case .delete: return .moveToTrash
            case .commandF: return .search
            }
        case .readingText, .searchField:
            return nil
        }
    }
}
