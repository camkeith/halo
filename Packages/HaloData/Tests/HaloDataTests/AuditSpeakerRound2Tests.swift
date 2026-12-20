import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Audit round 2 (run): the name guard, the stale Save and the interplay with agent memory. Kept from the audit.
@Suite struct AuditSpeakerRound2Tests {
    private func pass(
        _ store: LocalStore, _ id: String, _ lines: [(Int, Int, String, Int?)], track: MeetingTrack = .others
    ) async throws {
        try await store.replaceSegments(
            meetingID: id, track: track,
            with: lines.map { MeetingSegmentDraft(startMs: $0.0, endMs: $0.1, text: $0.2, speaker: $0.3) },
            engine: "parakeetUltra", ms: 1)
    }

    /// A call with two separated speakers on the call track, done, with a block per line.
    private func namedCall(_ store: LocalStore, name: String) async throws -> (id: String, speakers: [String]) {
        let id = try await finishedMeeting(
            store, at: askEpoch, seconds: 4, state: .processing, audioExpiresAt: askEpoch.addingTimeInterval(86_400))
        try await pass(store, id, [(0, 900, "Harbor opens in May", 0), (1_500, 2_400, "Docks are full", 1)])
        try await store.setMeetingState(id: id, .done)
        let speakers = try await store.meetingSpeakers(id: id).map(\.id)
        try #require(speakers.count == 2)
        try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: name], at: askEpoch)
        return (id, speakers)
    }

    private func block(_ store: LocalStore, startingAt ms: Int) async throws -> String {
        try #require(
            try await store.withDatabase {
                try String.fetchOne($0, sql: "SELECT id FROM transcript_block WHERE start_ms = ?", arguments: [ms])
            })
    }

    private func sound(_ store: LocalStore) async throws -> Bool {
        try await store.withDatabase { db in
            try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
                && String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
        }
    }

    // MARK: Memory

    /// Remember a line of a named speaker: the memory holds the line's words, never the speaker's name, so a rename
    /// and a cleared name leave the memory as it was. Delete Now takes the name, the line and the memory.
    @Test func rememberThenRenameThenDelete() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let (call, speakers) = try await namedCall(store, name: "Jon \(token)")
            let memory = try await store.save(
                "Harbor opens in May",
                from: .taken(MemoryItem(.meeting, id: call, blockID: try await block(store, startingAt: 0))))
            let hits = try await store.withDatabase { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT count(*) FROM memory WHERE instr(words, ?) > 0
                        """, arguments: [token])
            }
            #expect(hits == 0)
            try await store.nameMeetingSpeakers(meetingID: call, names: [speakers[0]: "Cameron"], at: askEpoch)
            try await store.nameMeetingSpeakers(meetingID: call, names: [speakers[0]: nil], at: askEpoch)
            #expect(try await store.memories().map(\.memoryID) == [memory])
            #expect(try await store.memories().first?.sources.map(\.isMissing) == [false])
            _ = try await store.trashMeeting(id: call, at: askEpoch)
            try await store.deleteMeetingNow(id: call)
            #expect(try await store.memories().isEmpty)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await sound(store))
        }
    }

    /// Forget a memory taken from a named speaker's line: the speaker and its name stay (they are not the memory's
    /// words), the store stays sound, and deleting the meeting afterwards still takes the name.
    @Test func forgetThenDelete() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let (call, speakers) = try await namedCall(store, name: "Jon \(token)")
            let memory = try await store.save(
                "Harbor opens in May",
                from: .taken(MemoryItem(.meeting, id: call, blockID: try await block(store, startingAt: 0))))
            let question = try await store.memoryForgetQuestion(id: memory)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await store.memories().isEmpty)
            #expect(try await store.meetingSpeakers(id: call).map(\.name) == ["Jon \(token)", nil])
            #expect(try await sound(store))
            // Undo of the naming still works after Forget.
            try await store.nameMeetingSpeakers(meetingID: call, names: [speakers[0]: "Cameron"], at: askEpoch)
            _ = try await store.trashMeeting(id: call, at: askEpoch)
            try await store.deleteMeetingNow(id: call)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// Redact the remembered line of the only speaker who said it: the memory, the speaker and its typed name go, in
    /// the tables, the journal and the database pages.
    @Test func redactTheRememberedLineOfANamedSpeaker() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let (call, speakers) = try await namedCall(store, name: "Jon \(token)")
            try await store.nameMeetingSpeakers(
                meetingID: call, names: [speakers[0]: "Jon \(token) Rivera"], at: askEpoch)
            try await store.save(
                "Harbor opens in May",
                from: .taken(MemoryItem(.meeting, id: call, blockID: try await block(store, startingAt: 0))))
            let line = try #require(
                try await store.meetingSegments(id: call).first { $0.text == "Harbor opens in May" })
            try await store.redactMeetingSegment(meetingID: call, segmentID: line.id)
            #expect(try await store.memories().isEmpty)
            #expect(try await store.meetingSpeakers(id: call).map(\.id) == [speakers[1]])
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await sound(store))
        }
    }

    /// A Forget's question names the items that hold the memory's words. A speaker's typed name is words the owner
    /// typed, like a call title, and the question reads it.
    @Test func forgetQuestionAndASpeakerName() async throws {
        try await withAskStore { store, _ in
            let token = memoryToken()
            let words = "Jon \(token) leads Harbor"
            let id = try await store.tell(words)
            let (call, _) = try await namedCall(store, name: words)
            let titled = try await finishedMeeting(store, at: askEpoch, title: words, state: .done)
            let places = try await store.memoryForgetQuestion(id: id).alsoIn.map(\.id)
            #expect(places.contains(titled))
            #expect(places.contains(call))
        }
    }

    // MARK: Stale save and the guard

    /// A stale Save that also names a speaker of another meeting is refused whole; nothing is written.
    @Test func aStaleSaveWithAForeignSpeakerWritesNothing() async throws {
        try await withAskStore { store, _ in
            let (one, speakers) = try await namedCall(store, name: "Jon")
            let (_, theirs) = try await namedCall(store, name: "Ana")
            try await pass(store, one, [(0, 2_400, "Harbor opens in May", 0)])
            #expect(try await store.meetingSpeakers(id: one).count == 1)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.nameMeetingSpeakers(
                    meetingID: one, names: [speakers[0]: "Cameron", speakers[1]: "Gone", theirs[0]: "Hijack"],
                    at: askEpoch)
            }
            #expect(try await store.meetingSpeakers(id: one).compactMap(\.name).allSatisfy { $0 != "Cameron" })
        }
    }

    /// A Save that names only speakers a Redo removed writes no change set and no field.
    @Test func aSaveOfOnlyGoneSpeakersWritesNothing() async throws {
        try await withAskStore { store, _ in
            let (id, speakers) = try await namedCall(store, name: "Jon")
            try await store.removeAllSpeakersForAudit(id)
            let before = try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT count(*) FROM change_set") }
            #expect(
                try await store.nameMeetingSpeakers(
                    meetingID: id, names: [speakers[0]: "Cameron", speakers[1]: "Ana"], at: askEpoch) == nil)
            let after = try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT count(*) FROM change_set") }
            #expect(after == before)
        }
    }

    /// The store keeps no name that draws nothing, whoever writes; a lookalike is a name since round 3 (D9).
    @Test(
        arguments: [
            ("\u{3164}", nil), ("\u{2800}", nil), ("\u{FFA0}", nil), ("\u{041C}\u{0435}\u{3164}", "\u{041C}\u{0435}"),
            ("\u{1D0D}\u{1D07}", "\u{1D0D}\u{1D07}"),
        ] as [(String, String?)])
    func theStoreAndBlankLetters(_ name: String, _ kept: String?) async throws {
        try await withAskStore { store, _ in
            let (id, speakers) = try await namedCall(store, name: "Jon")
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: name], at: askEpoch)
            let stored = try await store.meetingSpeakers(id: id).first?.name
            #expect(stored == kept)
        }
    }
}

extension LocalStore {
    /// A Redo that found no speakers: the lines lose their speaker and cleanup removes every speaker.
    fileprivate func removeAllSpeakersForAudit(_ id: String) async throws {
        try await replaceSegments(
            meetingID: id, track: .others,
            with: [MeetingSegmentDraft(startMs: 0, endMs: 2_400, text: "Harbor opens in May", speaker: nil)],
            engine: "parakeetUltra", ms: 1)
        let left = try await meetingSpeakers(id: id)
        #expect(left.isEmpty)
    }
}
