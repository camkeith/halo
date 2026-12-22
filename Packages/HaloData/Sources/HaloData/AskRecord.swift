import CryptoKit
import Foundation
import HaloCore

/// An attachment of a draft that has not been sent (add-ask D3 rule 3): its content, hash and metadata in memory
/// only. A send writes it to the library when the version names its hash and no stored content has that hash yet.
public struct AskDraftAttachment: Sendable {
    public enum Content: Sendable {
        case data(Data)
        /// A large file read from the owner's file when the message is sent, never copied before.
        case file(URL)
    }

    /// SHA-256 of the content, lowercase hex.
    public let hash: String
    public let content: Content
    public let byteCount: Int
    /// The reader's kind code (`pdf`, `image`, `text`, `pasted`, ...).
    public var kind: String
    public var uti: String?
    public var extractedText: String?
    public var pageCount: Int?
    public var lineCount: Int?
    /// PNG, at most 96 by 96 points at 2x.
    public var thumbnail: Data?

    public init(
        data: Data, kind: String, uti: String? = nil, extractedText: String? = nil, pageCount: Int? = nil,
        lineCount: Int? = nil, thumbnail: Data? = nil, retainingFileAt fileURL: URL? = nil
    ) {
        self.hash = Self.hex(SHA256.hash(data: data))
        // The store verifies these same bytes by count and hash if a draft retains only its source URL.
        self.content = fileURL.map(Content.file) ?? .data(data)
        self.byteCount = data.count
        self.kind = kind
        self.uti = uti
        self.extractedText = extractedText
        self.pageCount = pageCount
        self.lineCount = lineCount
        self.thumbnail = thumbnail
    }

    /// Hashes the file in 1 MB reads, so its bytes are never held in memory here.
    public init(
        fileURL: URL, kind: String, uti: String? = nil, extractedText: String? = nil, pageCount: Int? = nil,
        lineCount: Int? = nil, thumbnail: Data? = nil
    ) throws {
        var hasher = SHA256()
        var count = 0
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: AttachmentFile.defaultFrameBytes), !chunk.isEmpty {
                hasher.update(data: chunk)
                count += chunk.count
            }
        } catch {
            throw StoreError.invalidAttachment
        }
        self.hash = Self.hex(hasher.finalize())
        self.content = .file(fileURL)
        self.byteCount = count
        self.kind = kind
        self.uti = uti
        self.extractedText = extractedText
        self.pageCount = pageCount
        self.lineCount = lineCount
        self.thumbnail = thumbnail
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Stored attachment content's metadata. The file id and the wrapped key never leave the store.
public struct AskBlob: Equatable, Sendable {
    public let hash: String
    public let kind: String
    public let uti: String?
    public let byteCount: Int
    public let extractedText: String?
    public let pageCount: Int?
    public let lineCount: Int?
    public let thumbnail: Data?
    public let createdAt: Date
}

/// One chat as Recent, the chat list and Trash read it. `latestState` is the state of the reply at the end of the
/// selected path, or nil before the first reply starts.
public struct AskConversationRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let createdAt: Date
    public let updatedAt: Date
    public let trashedAt: Date?
    public let lastModelID: String?
    public let latestState: AskReplyState?
}

/// What a reply looked at (D8): the kinds searched, the passages shown and the items they came from.
public struct AskEvidenceRecord: Equatable, Sendable {
    /// Stored among the kinds when the owner's preferences did not fit into the prompt. It is no kind of item.
    public static let preferencesLeftOut = "preferences-left-out"

    public var kinds: [String]
    public var passages: Int
    public var items: Int
    /// The days Halo read from the question; nil when it read none.
    public var dates: AskSearchedDates?

    public init(kinds: [String], passages: Int, items: Int, dates: AskSearchedDates? = nil) {
        self.kinds = kinds
        self.passages = passages
        self.items = items
        self.dates = dates
    }
}

/// Meeting content and renderer metadata from the same encrypted database snapshot.
public struct AskMeetingTranscript: Sendable {
    public let title: String?
    public let inPerson: Bool
    public let speakerOthers: String?
    public let redactionGeneration: Int
    public let segments: [MeetingSegment]
    /// The highest label of any segment. A title from an invitation, or a room with other people in it, is mixed.
    public let taint: TaintLabel
}

/// A note's current text with the labels of what it shows.
public struct AskNoteText: Sendable {
    public let body: String
    /// Nil when the stored labels cannot be read.
    let runs: [TaintRun]?
    let titleTaint: TaintLabel

    /// The highest label of the title and `range`, in UTF-16 units. Text whose label is unknown is someone else's.
    public func taint(in range: Range<Int>) -> TaintLabel {
        guard let runs, let words = try? TaintRuns.maximum(in: range, count: body.utf16.count, runs: runs) else {
            return .thirdParty
        }
        return TaintRuns.maximum(words, titleTaint)
    }
}

/// One numbered passage a reply showed (D8). `excerpt` and `title` are copies of the source; both are cleared and
/// `excerptRemoved` is set when the source is deleted (D14 derived data).
public struct AskSourceRecord: Equatable, Sendable {
    public var number: Int
    /// `dictation`, `note`, `meeting`, `chat` or `attachment`.
    public var kind: String
    public var itemID: String
    /// UTF-16 offsets of the cited words in the item's text.
    public var spanStart: Int?
    public var spanEnd: Int?
    public var excerpt: String?
    public var excerptRemoved: Bool
    public var title: String?
    public var itemDate: Date?
    /// The revision date of a superseded note passage.
    public var earlierVersionDate: Date?
    /// Present for new meeting excerpts. Older excerpts were recorded before the first redaction.
    public var meetingGeneration: Int?
    /// The in-memory capability for an indexed excerpt. Saved replies resolve citations by reply and number.
    public var indexedCitation: RetrievalPassage.Citation?

    public init(
        number: Int, kind: String, itemID: String, spanStart: Int? = nil, spanEnd: Int? = nil, excerpt: String? = nil,
        excerptRemoved: Bool = false, title: String? = nil, itemDate: Date? = nil,
        earlierVersionDate: Date? = nil, meetingGeneration: Int? = nil,
        indexedCitation: RetrievalPassage.Citation? = nil
    ) {
        self.number = number
        self.kind = kind
        self.itemID = itemID
        self.spanStart = spanStart
        self.spanEnd = spanEnd
        self.excerpt = excerpt
        self.excerptRemoved = excerptRemoved
        self.title = title
        self.itemDate = itemDate
        self.earlierVersionDate = earlierVersionDate
        self.meetingGeneration = meetingGeneration
        self.indexedCitation = indexedCitation
    }
}

/// The service's memory estimate at the time it refused the reply.
public struct AskMemoryRefusal: Equatable, Sendable {
    public let neededBytes: Int64
    public let freeBytes: Int64

    public init(neededBytes: Int64, freeBytes: Int64) {
        self.neededBytes = neededBytes
        self.freeBytes = freeBytes
    }

    private static let code = AskLogLine.FailureReason.notEnoughMemory.rawValue

    // Keep the provisional schema unchanged. Only the store encodes this numeric payload;
    // the exposed failure code and log line stay unchanged.
    var storedFailure: String { "\(Self.code):\(neededBytes):\(freeBytes)" }

    init?(storedFailure: String?) {
        guard let parts = storedFailure?.split(separator: ":"), parts.count == 3, parts[0] == Self.code,
            let needed = Int64(parts[1]), let free = Int64(parts[2]), needed > 0, free >= 0
        else { return nil }
        self.init(neededBytes: needed, freeBytes: free)
    }
}

/// The parts of a stored reply that `AskReply` does not carry.
public struct AskReplyDetails: Equatable, Sendable {
    public let replyID: String
    public let versionID: String
    public let durationMilliseconds: Int?
    /// A failure code (`AskLogLine.FailureReason`, or `interrupted` for a reply cut off by a quit).
    public let failure: String?
    public let memoryRefusal: AskMemoryRefusal?
    public let evidence: AskEvidenceRecord?
    public let sources: [AskSourceRecord]
    /// How many wishes about answers were in its prompt, or in an earlier reply's that it read.
    public let preferences: Int
    /// Forget cleared it: it used a memory, or repeated its words.
    public let isForgotten: Bool
    /// What its tools read, changed or offered, in order (add-agent-tools D8).
    public let steps: [AskStepRecord]
    /// Its change cards with the items as they are now (D14). An observation of the chat follows them.
    public let changes: [AskChangeRecord]
    /// Nil before add-agent-tools, and for a reply that has not finished: the next message counts it as third-party.
    public let taint: TaintLabel?
}

public struct AskConversationSnapshot: Equatable, Sendable {
    public let thread: AskThread
    public let replies: [String: AskReplyDetails]
    public let blobs: [String: AskAttachmentCardMetadata]
    /// By the version that asked to remember it.
    public let memories: [String: AskSavedMemory]
    /// The versions that a dictation spoke, in whole or in part, which is still in Dictations.
    public let inDictations: Set<String>
}

/// Only what the thread needs to draw a sent card, not the extracted text or file bytes.
public struct AskAttachmentCardMetadata: Equatable, Sendable {
    public let kind: String
    public let pageCount: Int?
    public let lineCount: Int?
    public let thumbnail: Data?
}

/// What `trashRows()` lists.
public enum TrashKind: String, Equatable, Sendable {
    case note
    /// A deleted meeting (add-meeting-capture D6).
    case meeting
    /// A deleted conversation Always-on heard (add-always-on D8): a `meeting` row by its origin.
    case heard
    case chat
    /// A deleted dictation (add-trash-everywhere D1).
    case dictation
    /// A dictionary entry moved to Trash (issue 169).
    case word
    /// A learned spelling whose word stayed (issue 169).
    case spelling
    /// A suggestion Clear Learned Words or Delete All Words moved to Trash (issue 169).
    case suggestion
    /// A snippet removed with other snippets (issue 169).
    case snippet

    /// A dictionary or snippet row, not a note, meeting or chat.
    public var isPersonalization: Bool {
        switch self {
        case .word, .spelling, .suggestion, .snippet: true
        case .note, .meeting, .heard, .chat, .dictation: false
        }
    }
}

/// One row of `list_items` (add-agent-tools D5): no text of the item, only its title with the title's label.
public struct AskItemRow: Equatable, Sendable {
    public let kind: SearchScope
    public let id: String
    public let title: String
    public let date: Date?
    public let label: TaintLabel
}
