import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Audit round 4 (run): the call audio name through separation, Undo and Forget. Kept from the audit.
@Suite struct AuditSpeakerRound4Tests {
    private func pass(
        _ store: LocalStore, _ id: String, _ lines: [(Int, Int, String, Int?)], track: MeetingTrack = .others
    ) async throws {
        try await store.setMeetingState(id: id, .processing)
        try await store.replaceSegments(
            meetingID: id, track: track,
            with: lines.map { MeetingSegmentDraft(startMs: $0.0, endMs: $0.1, text: $0.2, speaker: $0.3) },
            engine: "parakeetUltra", ms: 1)
        try await store.setMeetingState(id: id, .done)
    }

    private func labelled(_ store: LocalStore, _ label: String) async throws -> String {
        let id = try await finishedMeeting(
            store, at: askEpoch, seconds: 4, state: .processing, audioExpiresAt: askEpoch.addingTimeInterval(86_400))
        try await pass(store, id, [(0, 900, "Harbor opens in May", nil)])
        try await store.renameOthersSpeaker(id: id, label: label, at: askEpoch)
        return id
    }

    private func sets(_ store: LocalStore, _ id: String, _ key: String) async throws -> [String] {
        try await store.withDatabase { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM change_set WHERE message_key = ? AND id IN (
                      SELECT change_set_id FROM change_field
                      WHERE object_kind = 'meeting' AND object_id = ? AND field_name = 'speaker_others')
                    ORDER BY rowid
                    """, arguments: [key, id])
        }
    }

    private let separated: [(Int, Int, String, Int?)] = [
        (0, 900, "Harbor opens in May", 0), (1_500, 2_400, "Docks are full", 1),
    ]

    /// One clear for the first separation; the same pass again writes nothing more.
    @Test func oneClearPerSeparation() async throws {
        try await withAskStore { store, _ in
            let id = try await labelled(store, "Acme call")
            try await pass(store, id, separated)
            try await pass(store, id, separated)
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            let clears = try await sets(store, id, "meeting.speakersReplaceCallName")
            #expect(clears.count == 1)
            #expect(
                try await store.changeMessage(id: clears[0]).hasPrefix(
                    "Replaced the call audio name with speakers in a meeting"))
            // Undo puts it back, and the next separating Redo clears it again with a new set.
            _ = try await store.undoChangeSet(id: clears[0], at: askEpoch)
            #expect(try await store.meeting(id: id)?.speakerOthers == "Acme call")
            try await pass(store, id, separated)
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            #expect(try await sets(store, id, "meeting.speakersReplaceCallName").count == 2)
        }
    }

    /// A pass that finds no call speakers, and a pass on the owner's track, keep the call audio name.
    @Test func onlyCallSpeakersClearIt() async throws {
        try await withAskStore { store, _ in
            let id = try await labelled(store, "Acme call")
            try await pass(store, id, [(0, 900, "Harbor opens in May", nil), (1_000, 1_900, "More", nil)])
            #expect(try await store.meeting(id: id)?.speakerOthers == "Acme call")
            try await pass(store, id, [(0, 900, "Hello", 0), (1_000, 1_900, "Hi", 1)], track: .me)
            #expect(try await store.meeting(id: id)?.speakerOthers == "Acme call")
            #expect(try await sets(store, id, "meeting.speakersReplaceCallName").isEmpty)
        }
    }

    /// The renaming set keeps the name for Undo after the clear: undoing the clear is the way back.
    @Test func theRenameStaysUndoable() async throws {
        try await withAskStore { store, _ in
            let id = try await labelled(store, "Acme call")
            try await pass(store, id, separated)
            let clear = try #require(try await sets(store, id, "meeting.speakersReplaceCallName").first)
            _ = try await store.undoChangeSet(id: clear, at: askEpoch)
            #expect(try await store.meeting(id: id)?.speakerOthers == "Acme call")
        }
    }

    /// Erase after an Undo of the clear: the label and every journal value that says it go, and no Undo brings the
    /// words back.
    @Test func eraseLeavesNothingToUndo() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let id = try await labelled(store, words)
            try await pass(store, id, separated)
            let clear = try #require(try await sets(store, id, "meeting.speakersReplaceCallName").first)
            _ = try await store.undoChangeSet(id: clear, at: askEpoch)
            // Forget without Erase earlier text: the hidden name stays where nobody sees it.
            var question = try await store.memoryForgetQuestion(id: memory)
            try await store.forgetMemory(question, eraseDictation: false, removeEarlier: false)
            #expect(try await store.meeting(id: id)?.speakerOthers == words)
            let again = try await store.save(words, from: .typed(typed(words)))
            question = try await store.memoryForgetQuestion(id: again)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            #expect(try await remains(of: token, store, fixture) == [])
            let all = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT change_set_id FROM change_field
                        WHERE object_kind = 'meeting' AND object_id = ? AND field_name = 'speaker_others'
                        """, arguments: [id])
            }
            for set in all {
                _ = try? await store.undoChangeSet(id: set, at: askEpoch)
                #expect(try await store.meeting(id: id)?.speakerOthers?.contains(token) != true)
            }
            #expect(try await remains(of: token, store, fixture) == [])
            let forgot = try #require(try await sets(store, id, "meeting.forgetCallName").first)
            #expect(
                try await store.changeMessage(id: forgot).hasPrefix(
                    "Forgot a hidden call audio name in a meeting"))
        }
    }
}
