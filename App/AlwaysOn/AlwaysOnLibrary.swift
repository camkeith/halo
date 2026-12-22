import Foundation

/// The store calls Always-on makes (add-always-on D2, D6, D9, D19), as narrow as it needs. `AlwaysOnLibraryStore.swift`
/// conforms `LocalStore` to it, and tests use that or `InMemoryAlwaysOnLibrary`. The methods say `heard`, as the store
/// does, because its `conversation` is an Ask chat.
nonisolated protocol AlwaysOnLibrary: Sendable {
    /// Inserts a conversation that starts recording and returns its id. `textExpiresAt` nil keeps the words forever.
    func createHeard(id: UUID, startedAt: Date, language: String?, textExpiresAt: Date?) async throws -> String
    /// Opens the conversation's journal for a piece that begins `startOffsetMs` into it.
    func beginHeardPiece(id: String, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date) async throws
    /// Seals whole seconds into the open piece.
    func appendHeardAudio(id: String, samples: [Float]) async throws
    /// Seals the open piece's tail.
    func finishHeardPiece(id: String) async throws
    /// Marks samples of the conversation, counted from its first, as a dictation's. A range may repeat or overlap one
    /// stored before; the store keeps their union.
    func addHeardDictation(id: String, samples: Range<Int>) async throws
    /// The conversation stopped recording and waits for its transcript.
    func finishHeard(id: String, endedAt: Date) async throws
    /// Writes `samples` of the conversation again as silence under a new key and removes the words made from them
    /// (D6.8). It may come after the conversation ended, and it may repeat.
    func zeroHeard(id: String, samples: Range<Int>) async throws
    /// Asks for the transcript of a conversation again when it was written before a late zero, which takes whole lines
    /// and so also words beside the range. Nothing changes for one that records, waits already or is in Trash.
    func transcribeHeardAgain(id: String) async throws
    /// Erases a conversation that stopped and has no words, with its audio. False, and nothing changes, when it has
    /// words or audio that no pass has read.
    func discardHeard(id: String) async throws -> Bool
    /// Whether the conversation has any words.
    func heardHasWords(id: String) async throws -> Bool
    /// The conversations that stopped and have no transcript yet, oldest first.
    func waitingHeard() async throws -> [AlwaysOnWaitingConversation]

    /// How many conversations have words older than `textBefore`, or audio older than `audioBefore`; nil counts
    /// nothing on that side.
    func heardCount(textBefore: Date?, audioBefore: Date?) async throws -> Int
    /// The bytes every conversation's audio uses.
    func heardBytes() async throws -> Int
    /// Recomputes both windows of every conversation and sweeps what has expired. The store logs what it erased.
    func applyHeardWindows(textSeconds: TimeInterval?, audioSeconds: TimeInterval, at instant: Date) async throws
    /// Delete All Conversations…: every one that stopped, to Trash. Returns the change sets for Undo.
    func trashAllHeard(at time: Date) async throws -> [String]
    /// Erase Immediately: every one that stopped, in Trash or not. Returns how many.
    func deleteAllHeardNow() async throws -> Int
}

/// A conversation that stopped and has no transcript yet.
nonisolated struct AlwaysOnWaitingConversation: Sendable, Equatable {
    var id: String
    /// When its audio is erased, transcribed or not (D9).
    var audioExpiresAt: Date
}
