/// Failures of the local store. The case name is the only text that may be logged.
/// `description` is the case name alone, so `String(describing:)` never carries a duplicate's term.
public enum StoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case fileSystem
    case cipherMismatch
    case wrongKey
    case plaintextDatabase
    case recoveryRequired
    case wrongRecoverySecret
    case invalidQuery
    case checkpointIncomplete
    case invalidAudio
    case invalidPath
    case notOpen
    case invalidJournal
    case invalidFolder
    case invalidTag
    case tagExists
    /// A dictionary entry or snippet with the same key exists. The term is for the UI only, never a log.
    case duplicate(existingTerm: String)
    /// A term, alias or trigger with no letter or digit, or over its length limit.
    case invalidText
    /// A note not in Trash already has this title under `TitleKey`.
    case titleTaken
    /// A note moved past the version a multi-note write expected, or the library keeps another search model's
    /// vectors; nothing was written.
    case conflict
    /// A note not in Trash is already the daily note for that date.
    case dailyNoteExists
    /// Notes keep images (PNG, JPEG, HEIC, GIF, WebP, TIFF) and PDFs only.
    case attachmentType
    /// An attachment is over the 100 MB limit.
    case attachmentTooLarge
    /// An Ask attachment file that is missing, cut short or fails its tag, or a version that names content with no
    /// stored row and no draft.
    case invalidAttachment
    /// No Ask chat or version with that id, or one not on the selected path where one is required.
    case invalidChat
    /// The volume holding the library is out of space (a journal file write failed with `ENOSPC`).
    case diskFull

    var reason: String {
        switch self {
        case .fileSystem: "fileSystem"
        case .cipherMismatch: "cipherMismatch"
        case .wrongKey: "wrongKey"
        case .plaintextDatabase: "plaintextDatabase"
        case .recoveryRequired: "recoveryRequired"
        case .wrongRecoverySecret: "wrongRecoverySecret"
        case .invalidQuery: "invalidQuery"
        case .checkpointIncomplete: "checkpointIncomplete"
        case .invalidAudio: "invalidAudio"
        case .invalidPath: "invalidPath"
        case .notOpen: "notOpen"
        case .invalidJournal: "invalidJournal"
        case .invalidFolder: "invalidFolder"
        case .invalidTag: "invalidTag"
        case .tagExists: "tagExists"
        case .duplicate: "duplicate"
        case .invalidText: "invalidText"
        case .titleTaken: "titleTaken"
        case .conflict: "conflict"
        case .dailyNoteExists: "dailyNoteExists"
        case .attachmentType: "attachmentType"
        case .attachmentTooLarge: "attachmentTooLarge"
        case .invalidAttachment: "invalidAttachment"
        case .invalidChat: "invalidChat"
        case .diskFull: "diskFull"
        }
    }

    public var description: String { reason }
}
