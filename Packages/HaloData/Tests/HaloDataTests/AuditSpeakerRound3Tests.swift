import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Audit round 3 (run): Forget and Erase of speaker names and the call label, join chains, citations after renames
/// and Redo, and the consent flag. Kept from the audit.
@Suite struct AuditSpeakerRound3Tests {
    private func pass(
        _ store: LocalStore, _ id: String, _ lines: [(Int, Int, String, Int?)], track: MeetingTrack = .others
    ) async throws {
        try await store.replaceSegments(
            meetingID: id, track: track,
            with: lines.map { MeetingSegmentDraft(startMs: $0.0, endMs: $0.1, text: $0.2, speaker: $0.3) },
            engine: "parakeetUltra", ms: 1)
    }

    private func call(_ store: LocalStore) async throws -> (id: String, speakers: [String]) {
        let id = try await finishedMeeting(
            store, at: askEpoch, seconds: 4, state: .processing, audioExpiresAt: askEpoch.addingTimeInterval(86_400))
        try await pass(store, id, [(0, 900, "Harbor opens in May", 0), (1_500, 2_400, "Docks are full", 1)])
        try await store.setMeetingState(id: id, .done)
        return (id, try await store.meetingSpeakers(id: id).map(\.id))
    }

    private func sound(_ store: LocalStore) async throws -> Bool {
        try await store.withDatabase { db in
            try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
                && String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
        }
    }

    private func undoState(_ store: LocalStore, _ set: String) async throws -> String? {
        try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [set])
        }
    }

    // MARK: Forget and Erase

    /// A name the owner typed and then undid lives only in the journal: Forget offers it as earlier text and Erase
    /// takes it from the naming set and from the set Undo recorded.
    @Test func anUndoneNameIsEarlierTextAndErased() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let (id, speakers) = try await call(store)
            let set = try #require(
                try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: words], at: askEpoch))
            let undo = try await store.undoChangeSet(id: set, at: askEpoch)
            #expect(try await store.meetingSpeakers(id: id).first?.name == nil)
            let question = try await store.memoryForgetQuestion(id: memory)
            #expect(question.alsoIn.map(\.id) == [id])
            #expect(question.alsoIn.first?.earlier?.speakerNames.isEmpty == false)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await undoState(store, set) == "tombstone")
            if let recorded = undo.recordedChangeSetID {
                #expect(try await undoState(store, recorded) == "tombstone")
            }
            #expect(try await sound(store))
        }
    }

    /// One Save names two speakers; only the one that said the memory is erased, and the other keeps its name.
    @Test func eraseKeepsAnotherSpeakersName() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let (id, speakers) = try await call(store)
            try await store.nameMeetingSpeakers(
                meetingID: id, names: [speakers[0]: words, speakers[1]: "Ana"], at: askEpoch)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Bob"], at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: memory)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == ["Bob", "Ana"])
            #expect(try await sound(store))
        }
    }

    /// Forget without Erase earlier text leaves the journal; with it, nothing else in the store changes.
    @Test func forgetWithoutEarlierKeepsTheJournal() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let (id, speakers) = try await call(store)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: words], at: askEpoch)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Bob"], at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: memory)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: false)
            #expect(try await remains(of: token, store, fixture) != [])
        }
    }

    /// The renamed call audio is hidden once the call has speakers, and the owner can no longer rename it: the first
    /// separation clears it through the journal, so Forget offers it as earlier text and Erase takes it.
    @Test func aHiddenCallLabel() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let id = try await finishedMeeting(
                store, at: askEpoch, seconds: 4, state: .processing,
                audioExpiresAt: askEpoch.addingTimeInterval(86_400))
            try await pass(store, id, [(0, 900, "Harbor opens in May", nil)])
            try await store.setMeetingState(id: id, .done)
            try await store.renameOthersSpeaker(id: id, label: words, at: askEpoch)
            try await store.setMeetingState(id: id, .processing)
            try await pass(store, id, [(0, 900, "Harbor opens in May", 0), (1_500, 2_400, "Docks are full", 1)])
            try await store.setMeetingState(id: id, .done)
            let question = try await store.memoryForgetQuestion(id: memory)
            #expect(question.alsoIn.map(\.id) == [id])
            #expect(question.alsoIn.first?.earlier?.speakerNames.isEmpty == false)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
        }
    }

    /// An Undo of the clear puts back a name nobody sees; Erase clears it again, journaled, with no words left.
    @Test func anUndoneClearOfTheCallLabel() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let id = try await finishedMeeting(
                store, at: askEpoch, seconds: 4, state: .processing,
                audioExpiresAt: askEpoch.addingTimeInterval(86_400))
            try await pass(store, id, [(0, 900, "Harbor opens in May", nil)])
            try await store.setMeetingState(id: id, .done)
            try await store.renameOthersSpeaker(id: id, label: words, at: askEpoch)
            try await store.setMeetingState(id: id, .processing)
            try await pass(store, id, [(0, 900, "Harbor opens in May", 0), (1_500, 2_400, "Docks are full", 1)])
            try await store.setMeetingState(id: id, .done)
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            let clear = try #require(
                try await store.withDatabase { db in
                    try String.fetchOne(
                        db,
                        sql: """
                            SELECT change_set_id FROM change_field
                            WHERE object_kind = 'meeting' AND object_id = ? AND field_name = 'speaker_others'
                              AND after_value IS NULL ORDER BY rowid DESC LIMIT 1
                            """, arguments: [id])
                })
            // Nobody renamed it: the history says what happened.
            #expect(
                try await store.changeMessage(id: clear).hasPrefix(
                    "Replaced the call audio name with speakers in a meeting"))
            _ = try await store.undoChangeSet(id: clear, at: askEpoch)
            #expect(try await store.meeting(id: id)?.speakerOthers == words)
            let question = try await store.memoryForgetQuestion(id: memory)
            #expect(Set(question.alsoIn.map(\.id)) == [id])
            #expect(question.alsoIn.contains { $0.earlier?.hiddenCallLabel == true })
            // It is the meeting's current name, so it is not listed as an old speaker name (round 4).
            #expect(question.alsoIn.allSatisfy { $0.earlier?.speakerNames.isEmpty ?? true })
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            #expect(try await remains(of: token, store, fixture) == [])
            #expect(try await sound(store))
            let forgot = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT message_key FROM change_set WHERE id IN (
                          SELECT change_set_id FROM change_field
                          WHERE object_kind = 'meeting' AND object_id = ? AND field_name = 'speaker_others')
                        """, arguments: [id])
            }
            #expect(forgot.contains("meeting.forgetCallName"))
        }
    }

    /// A call label the transcript shows stays: the owner renames it, and Erase removes only earlier text.
    @Test func aShownCallLabelStays() async throws {
        try await withAskStore { store, _ in
            let token = memoryToken()
            let words = "Jon leads \(token)"
            let memory = try await store.save(words, from: .typed(typed(words)))
            let id = try await finishedMeeting(
                store, at: askEpoch, seconds: 4, state: .processing,
                audioExpiresAt: askEpoch.addingTimeInterval(86_400))
            try await pass(store, id, [(0, 900, "Harbor opens in May", nil)])
            try await store.setMeetingState(id: id, .done)
            try await store.renameOthersSpeaker(id: id, label: words, at: askEpoch)
            let question = try await store.memoryForgetQuestion(id: memory)
            #expect(question.alsoIn.first?.earlier?.hiddenCallLabel != true)
            try await store.forgetMemory(question, eraseDictation: true, removeEarlier: true)
            #expect(try await store.meeting(id: id)?.speakerOthers == words)
        }
    }

    // MARK: Join chains

    /// A heard speaker keeps its whole chain; speakers without lines that join into it, a loop without lines, and a
    /// speaker joined into that loop all go, with their names in the journal.
    @Test func chainsAndLoops() async throws {
        try await withAskStore { store, fixture in
            let token = memoryToken()
            let id = try await finishedMeeting(
                store, at: askEpoch, seconds: 8, state: .processing,
                audioExpiresAt: askEpoch.addingTimeInterval(86_400))
            try await pass(
                store, id,
                (0..<7).map { ($0 * 1_000, $0 * 1_000 + 900, "line \($0)", $0) })
            try await store.setMeetingState(id: id, .done)
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            try #require(s.count == 7)
            try await store.nameMeetingSpeakers(
                meetingID: id, names: Dictionary(uniqueKeysWithValues: (0..<7).map { (s[$0], "N\($0) \(token)") }),
                at: askEpoch)
            // 0 -> 1 -> 2 (chain), 3 -> 0 (into the chain, no lines later), 4 <-> 5 (loop), 6 -> 4 (into the loop).
            try await store.withWrite { db in
                for (from, to) in [(0, 1), (1, 2), (3, 0), (4, 5), (5, 4), (6, 4)] {
                    try db.execute(
                        sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[to], s[from]])
                }
            }
            try await store.setMeetingState(id: id, .processing)
            // Only speaker 0 is heard again, by overlap with its line.
            try await pass(store, id, [(0, 900, "line 0", 0)])
            let left = Set(try await store.meetingSpeakers(id: id).map(\.id))
            #expect(left == Set([s[0], s[1], s[2]]))
            let journal = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT coalesce(before_value, '') || coalesce(after_value, '') FROM change_field
                        WHERE object_kind = 'meetingSpeaker' AND (before_value IS NOT NULL OR after_value IS NOT NULL)
                        """)
            }
            #expect(
                journal.allSatisfy {
                    !$0.contains("N3") && !$0.contains("N4") && !$0.contains("N5") && !$0.contains("N6")
                })
            #expect(try await sound(store))
            _ = try await store.trashMeeting(id: id, at: askEpoch)
            try await store.deleteMeetingNow(id: id)
            #expect(try await remains(of: token, store, fixture) == [])
        }
    }

    /// A loop that a heard speaker joins into is kept and the walk ends.
    @Test func aHeardSpeakerJoinedIntoALoop() async throws {
        try await withAskStore { store, _ in
            let id = try await finishedMeeting(
                store, at: askEpoch, seconds: 4, state: .processing,
                audioExpiresAt: askEpoch.addingTimeInterval(86_400))
            try await pass(store, id, [(0, 900, "a", 0), (1_000, 1_900, "b", 1), (2_000, 2_900, "c", 2)])
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.withWrite { db in
                for (from, to) in [(0, 1), (1, 2), (2, 1)] {
                    try db.execute(
                        sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[to], s[from]])
                }
            }
            try await pass(store, id, [(0, 2_900, "a b c", 0)])
            #expect(Set(try await store.meetingSpeakers(id: id).map(\.id)) == Set(s))
            #expect(try await sound(store))
        }
    }

    // MARK: Citations

    /// A citation's speaker follows the line through a rename and a Redo that keeps the speaker.
    @Test func citationsAfterRenameAndRedo() async throws {
        try await withAskStore { store, _ in
            let (id, speakers) = try await call(store)
            let input = try #require(try await store.meetingSummaryInput(id: id))
            try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test-model", milliseconds: 1, droppedLines: 0,
                    lines: input.segments.map { .init(kind: .decision, text: $0.text, segmentIDs: [$0.id]) }),
                for: input, at: askEpoch)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: askEpoch)
            var record = try #require(try await store.meetingSummary(meetingID: id))
            #expect(record.lines.map { $0.citations.map(\.speakerID) } == [[speakers[0]], [speakers[1]]])
            try await store.setMeetingState(id: id, .processing)
            try await pass(store, id, [(0, 950, "Harbor opens in May", 0), (1_450, 2_400, "Docks are full", 1)])
            try await store.setMeetingState(id: id, .done)
            #expect(try await store.meetingSpeakers(id: id).map(\.id) == speakers)
            record = try #require(try await store.meetingSummary(meetingID: id))
            #expect(record.lines.map { $0.citations.map(\.speakerID) } == [[speakers[0]], [speakers[1]]])
            // A Redo without separation keeps the speakers by overlap (D8), and so do the citations.
            try await store.setMeetingState(id: id, .processing)
            try await pass(store, id, [(0, 950, "Harbor opens in May", nil), (1_450, 2_400, "Docks are full", nil)])
            try await store.setMeetingState(id: id, .done)
            record = try #require(try await store.meetingSummary(meetingID: id))
            #expect(record.lines.map { $0.citations.map(\.speakerID) } == [[speakers[0]], [speakers[1]]])
        }
    }

    // MARK: Consent

    /// The flag is set only by a Redo the store accepts: paused and trashed meetings refuse it whole.
    @Test func consentOnlyWithAnAcceptedRedo() async throws {
        try await withAskStore { store, _ in
            let paused = try await finishedMeeting(store, at: askEpoch, seconds: 2, state: .paused)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.prepareFinalTranscript(id: paused, language: nil, comparesVoices: true)
            }
            #expect(try await store.meeting(id: paused)?.comparesVoices == false)
            let failed = try await finishedMeeting(store, at: askEpoch, seconds: 2, state: .failed)
            try await store.prepareFinalTranscript(id: failed, language: "ja", comparesVoices: true)
            let record = try await store.meeting(id: failed)
            #expect(record?.comparesVoices == true && record?.state == .processing && record?.language == "ja")
            // A later plain Redo does not take the choice back.
            try await store.setMeetingState(id: failed, .done)
            try await store.prepareFinalTranscript(id: failed, language: nil)
            #expect(try await store.meeting(id: failed)?.comparesVoices == true)
        }
    }
}
