import Foundation
import HaloData

/// `LocalStore` as the library Always-on writes to (add-always-on D19). The heard store (`LocalStore+Heard`) has the
/// protocol's other methods under the same names. A conversation has one track, Me.
extension LocalStore: AlwaysOnLibrary {
    func beginHeardPiece(id: String, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date) async throws {
        try await beginMeetingJournal(
            id: id, track: .me, startOffsetMs: startOffsetMs, createdAt: createdAt, audioExpiresAt: audioExpiresAt)
    }

    func appendHeardAudio(id: String, samples: [Float]) async throws {
        try await appendMeetingAudio(id: id, track: .me, samples: samples)
    }

    func finishHeardPiece(id: String) async throws { try await finishMeetingJournal(id: id, track: .me) }

    /// The store logs what the sweep erased.
    func applyHeardWindows(textSeconds: TimeInterval?, audioSeconds: TimeInterval, at instant: Date) async throws {
        try await applyHeardRetention(textSeconds: textSeconds, audioSeconds: audioSeconds, at: instant)
    }

    /// A pass that failed leaves its conversation `failed`, which waits like the others: nobody is there to press Retry.
    func waitingHeard() async throws -> [AlwaysOnWaitingConversation] {
        var waiting: [AlwaysOnWaitingConversation] = []
        for id in try await heardIDs(in: [.interrupted, .processing, .failed]) {
            guard let record = try await meeting(id: id) else { continue }
            waiting.append(
                AlwaysOnWaitingConversation(
                    id: id, audioExpiresAt: record.recordings.compactMap(\.audioExpiresAt).min() ?? .distantPast))
        }
        return waiting
    }

    func transcribeHeardAgain(id: String) async throws {
        guard let record = try await meeting(id: id), record.state == .done, record.trashedAt == nil else { return }
        try await prepareFinalTranscript(id: id, language: nil)
    }

    func heardHasWords(id: String) async throws -> Bool { try await !meetingSegments(id: id).isEmpty }
}
