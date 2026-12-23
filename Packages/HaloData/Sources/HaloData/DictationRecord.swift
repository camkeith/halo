import Foundation
import HaloCore

/// Where a dictation is in its life. `recording` while the journal is open, `untranscribed` when audio is kept
/// without text (a failed transcription or a crash), `done` once it has text.
public enum DictationState: String, Sendable {
    case recording
    case untranscribed
    case done
}

/// The stored code for how a dictation settled. `recovered` is written only by crash recovery.
public enum DictationOutcomeCode: String, Sendable, CaseIterable {
    case inserted
    case insertedUnverified
    case copied
    case held
    case cancelled
    case failed
    case recovered
}

/// One Dictations list row. The preview is at most 200 characters of the shown text, never the whole text.
public struct DictationSummary: Equatable, Sendable {
    public let id: String
    public let createdAt: Date
    public let preview: String
    public let fieldGroupID: UUID?
    public let appName: String?
    public let audioMilliseconds: Int?
    public let state: DictationState
    public let outcome: DictationOutcomeCode?
    public let recovered: Bool
    /// True when the shown text is the raw text (no cleanup, or the AI edit was undone), so no fineness line shows.
    public let shownEqualsRaw: Bool
    /// The session language and the engine of the current text (raw values), for the row's Retry menu.
    public let language: String?
    public let engine: String?
    /// True when a readable recording exists, so the row can offer Play and Retry.
    public let hasAudio: Bool
    /// True when a cleaned text differs from the raw text (Undo AI Edit applies), and whether that edit is undone.
    public let cleanedDiffers: Bool
    public let aiEditUndone: Bool
    /// True when the dictation has corrected text, which Undo AI Edit does not change (add-personalization D23).
    public let corrected: Bool
    /// The full saved text has content that Copy can write.
    public let hasCopyText: Bool
    /// The short title Halo wrote for this dictation, for display only (add-notes-ai D13). It never replaces the
    /// item's own words: Ask, the graph, exports and the vault read the text. Filled in beside the row, so a store
    /// that knows nothing of titles returns nil.
    public var writtenTitle: String?

    public init(
        id: String, createdAt: Date, preview: String, appName: String?, audioMilliseconds: Int?,
        state: DictationState, outcome: DictationOutcomeCode?, recovered: Bool, shownEqualsRaw: Bool,
        language: String? = nil, engine: String? = nil, hasAudio: Bool = false, cleanedDiffers: Bool = false,
        aiEditUndone: Bool = false, corrected: Bool = false, hasCopyText: Bool = true, fieldGroupID: UUID? = nil,
        writtenTitle: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.preview = preview
        self.fieldGroupID = fieldGroupID
        self.appName = appName
        self.audioMilliseconds = audioMilliseconds
        self.state = state
        self.outcome = outcome
        self.recovered = recovered
        self.shownEqualsRaw = shownEqualsRaw
        self.language = language
        self.engine = engine
        self.hasAudio = hasAudio
        self.cleanedDiffers = cleanedDiffers
        self.aiEditUndone = aiEditUndone
        self.corrected = corrected
        self.hasCopyText = hasCopyText
        self.writtenTitle = writtenTitle
    }
}

/// One dictation with every stored field. `cleanedText` equals `rawText` when no cleaned text was stored.
public struct DictationRecord: Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var expiresAt: Date
    public var bundleID: String?
    public var rawText: String
    public var cleanedText: String
    public var state: DictationState
    public var language: String?
    public var mode: String?
    public var appName: String?
    public var engine: String?
    public var audioMilliseconds: Int?
    public var decodeMilliseconds: Int?
    public var outcome: DictationOutcomeCode?
    public var cleanupModel: String?
    public var cleanupMilliseconds: Int?
    public var aiEditUndone: Bool
    public var recovered: Bool
    public var previousText: String?
    public var previousEngine: String?
    public var previousDecodeMilliseconds: Int?
    public var recordingID: String?
    public var audioExpiresAt: Date?
    /// True when a readable recording exists.
    public var hasAudio: Bool
    /// True when recovery found a corrupt frame before the last one and kept the file as it was.
    public var audioUnreadable: Bool
    /// The text saved by Correct… or by a replacement's Undo; it wins over the cleaned and raw text.
    public var correctedText: String?
    /// What personalization changed, in ordinal order, undone ones included.
    public var replacements: [StoredReplacement]
    /// Speech time and counted words of the current transcript (nil when not reported or stored before timing).
    public var speechMilliseconds: Int?
    public var wordCount: Int?
    /// Minutes east of UTC at the dictation's start, frozen when the row was created.
    public var timeZoneOffsetMinutes: Int?
    /// The short title Halo wrote, for display only (add-notes-ai D13); filled in beside the record.
    public var writtenTitle: String?

    public var shownText: String {
        DictationShownText.select(
            raw: rawText, cleaned: cleanedText, corrected: correctedText, aiEditUndone: aiEditUndone)
    }

    public init(
        id: String, createdAt: Date, expiresAt: Date, bundleID: String?, rawText: String, cleanedText: String,
        state: DictationState, language: String?, mode: String?, appName: String?, engine: String?,
        audioMilliseconds: Int?, decodeMilliseconds: Int?, outcome: DictationOutcomeCode?, cleanupModel: String?,
        cleanupMilliseconds: Int?, aiEditUndone: Bool, recovered: Bool, previousText: String?,
        previousEngine: String?, previousDecodeMilliseconds: Int?, recordingID: String?, audioExpiresAt: Date?,
        hasAudio: Bool, audioUnreadable: Bool, correctedText: String? = nil, replacements: [StoredReplacement] = [],
        speechMilliseconds: Int? = nil, wordCount: Int? = nil, timeZoneOffsetMinutes: Int? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.bundleID = bundleID
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.state = state
        self.language = language
        self.mode = mode
        self.appName = appName
        self.engine = engine
        self.audioMilliseconds = audioMilliseconds
        self.decodeMilliseconds = decodeMilliseconds
        self.outcome = outcome
        self.cleanupModel = cleanupModel
        self.cleanupMilliseconds = cleanupMilliseconds
        self.aiEditUndone = aiEditUndone
        self.recovered = recovered
        self.previousText = previousText
        self.previousEngine = previousEngine
        self.previousDecodeMilliseconds = previousDecodeMilliseconds
        self.recordingID = recordingID
        self.audioExpiresAt = audioExpiresAt
        self.hasAudio = hasAudio
        self.audioUnreadable = audioUnreadable
        self.correctedText = correctedText
        self.replacements = replacements
        self.speechMilliseconds = speechMilliseconds
        self.wordCount = wordCount
        self.timeZoneOffsetMinutes = timeZoneOffsetMinutes
    }
}

/// One change personalization made to a dictation's text (add-personalization D10). `occurrence` counts from 0:
/// which occurrence of `replacement` in the shown text this change is. `ordinal` is the change's position in the
/// list the dictation was stored with; writers set it by position.
public struct StoredReplacement: Equatable, Sendable {
    public internal(set) var ordinal: Int
    public var original: String
    public var replacement: String
    public var occurrence: Int
    public var kind: Replacement.Kind
    public var source: Replacement.Source
    public var note: Replacement.Note?
    public var undone: Bool

    public init(
        original: String, replacement: String, occurrence: Int, kind: Replacement.Kind,
        source: Replacement.Source, note: Replacement.Note? = nil, undone: Bool = false
    ) {
        self.ordinal = 0
        self.original = original
        self.replacement = replacement
        self.occurrence = occurrence
        self.kind = kind
        self.source = source
        self.note = note
        self.undone = undone
    }
}

/// The words of one transcription and where they came from. A nil `cleanedText` stores the raw text as cleaned.
/// Engine and language are the raw values of `SpeechEngineID` and the session language.
public struct DictationTextFields: Equatable, Sendable {
    public var rawText: String
    public var cleanedText: String?
    public var cleanupModel: String?
    public var cleanupMilliseconds: Int?
    public var engine: String?
    public var language: String?
    public var audioMilliseconds: Int?
    public var decodeMilliseconds: Int?
    /// The replacement log stored with this text, replacing any earlier one.
    public var replacements: [StoredReplacement]
    /// The transcript's speech time (nil when the engine reports none) and its `SpeakingWords` count.
    public var speechMilliseconds: Int?
    public var wordCount: Int?

    public init(
        rawText: String, cleanedText: String? = nil, cleanupModel: String? = nil, cleanupMilliseconds: Int? = nil,
        engine: String?, language: String?, audioMilliseconds: Int?, decodeMilliseconds: Int?,
        replacements: [StoredReplacement] = [], speechMilliseconds: Int? = nil, wordCount: Int? = nil
    ) {
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.cleanupModel = cleanupModel
        self.cleanupMilliseconds = cleanupMilliseconds
        self.engine = engine
        self.language = language
        self.audioMilliseconds = audioMilliseconds
        self.decodeMilliseconds = decodeMilliseconds
        self.replacements = replacements
        self.speechMilliseconds = speechMilliseconds
        self.wordCount = wordCount
    }
}

/// What crash recovery found at open: dictations kept for transcription, and journals with no complete frame.
public struct DictationRecoveryCounts: Equatable, Sendable {
    public let recovered: Int
    public let empty: Int

    public init(recovered: Int, empty: Int) {
        self.recovered = recovered
        self.empty = empty
    }
}
