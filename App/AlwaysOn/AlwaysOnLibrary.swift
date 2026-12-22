import Foundation

/// The store calls Always-on makes (add-always-on D2, D6, D9), as narrow as it needs. The heard store
/// (`LocalStore+Heard`) is slice 1a's; this protocol is the seam between the two halves. `AlwaysOnLibraryStore.swift`
/// conforms `LocalStore` to it, and tests use `InMemoryAlwaysOnLibrary`. The methods say `heard`, as the store does,
/// because its `conversation` is an Ask chat.
nonisolated protocol AlwaysOnLibrary: Sendable {
    /// Opens a conversation and returns its id. `textExpiresAt` nil keeps the words forever.
    func createHeard(startedAt: Date, language: String?, textExpiresAt: Date?) async throws -> String
    /// Opens the conversation's journal for a piece that begins `startOffsetMs` into it.
    func beginHeardPiece(id: String, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date) async throws
    /// Seals whole seconds into the open piece.
    func appendHeardAudio(id: String, samples: [Float]) async throws
    /// A dictation span, in milliseconds from the conversation's start. A span may repeat or overlap one stored
    /// before; the store keeps their union.
    func addHeardDictationSpan(id: String, startMs: Int, endMs: Int) async throws
    /// Seals the open piece's tail.
    func finishHeardPiece(id: String) async throws
    /// The conversation stopped recording and waits for its transcript.
    func finishHeard(id: String, endedAt: Date, durationMs: Int) async throws
    /// Deletes a conversation that holds nothing: no second was written, or its transcript has no words.
    func discardHeard(id: String) async throws
    /// Writes `startSample..<endSample` of the conversation again as silence under a new key and removes the words
    /// made from it (D6.8). It may come after the conversation ended, and it may repeat.
    func zeroHeardAudio(id: String, startSample: Int, endSample: Int) async throws

    /// The finished conversations with no transcript yet, oldest first.
    func waitingHeard() async throws -> [AlwaysOnWaitingConversation]
    /// Whether the conversation's transcript has any words.
    func heardHasWords(id: String) async throws -> Bool

    /// How many conversations have words older than `textBefore`, or audio older than `audioBefore`; nil counts
    /// nothing on that side.
    func heardCount(textBefore: Date?, audioBefore: Date?) async throws -> Int
    /// The bytes every conversation's audio uses.
    func heardBytes() async throws -> Int64
    /// Recomputes both windows of every conversation and sweeps what has expired.
    func applyHeardRetention(textSeconds: TimeInterval?, audioSeconds: TimeInterval, at instant: Date)
        async throws -> AlwaysOnRetentionResult
    /// Delete All Conversations…: every one to Trash.
    func trashAllHeard(at instant: Date) async throws
    /// Erase Immediately.
    func deleteAllHeardNow() async throws
}

/// A finished conversation with no transcript yet.
nonisolated struct AlwaysOnWaitingConversation: Sendable, Equatable {
    var id: String
    /// When its audio is erased, transcribed or not (D9).
    var audioExpiresAt: Date
}

/// What one retention sweep erased. Counts only.
nonisolated struct AlwaysOnRetentionResult: Sendable, Equatable {
    var conversations = 0
    var audio = 0
}
