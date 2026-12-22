import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Independent audit attacks on the speaker store (add-meeting-speakers slice 1), kept as regression tests.
@Suite struct AuditSpeakerAttackTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func store(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
        await store.close()
    }

    private func pass(
        _ store: LocalStore, _ id: String, _ lines: [(Int, Int, String, Int?)], track: MeetingTrack = .others
    ) async throws {
        try await store.replaceSegments(
            meetingID: id, track: track,
            with: lines.map { MeetingSegmentDraft(startMs: $0.0, endMs: $0.1, text: $0.2, speaker: $0.3) },
            engine: "ultra", ms: 1)
    }

    private func transcript(_ lines: [(Int, Int, String, Int?)]) -> MeetingTranscript {
        MeetingTranscript(
            segments: lines.map {
                LiveTranscriptSegment(startMilliseconds: $0.0, endMilliseconds: $0.1, text: $0.2, speaker: $0.3)
            }, engine: .ultra, audioMilliseconds: 6_000, decodeMilliseconds: 1,
            speakers: [SeparatedSpeaker(speechMilliseconds: 1)])
    }

    private func speakerCount(_ store: LocalStore) async throws -> Int {
        try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting_speaker") ?? -1 }
    }

    /// A Save whose sheet was opened before a Redo removed one of its speakers skips that speaker and keeps the name
    /// typed for the one that still exists.
    @Test func aStaleSaveKeepsTheNamesItCan() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 2_000, "a", 0), (2_000, 4_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            // Redo hears only the first person.
            try await pass(store, id, [(0, 4_000, "a and b", 0)])
            #expect(try await store.meetingSpeakers(id: id).map(\.id) == [speakers[0]])
            try await store.nameMeetingSpeakers(
                meetingID: id, names: [speakers[0]: "Jon", speakers[1]: "Cameron"], at: start)
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == ["Jon"])
        }
    }

    /// An Undo of a name whose speaker a Redo removed is no longer possible and leaves no name behind.
    @Test func undoAfterRedoRemovedTheSpeakerIsATombstone() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 2_000, "a", 0), (2_000, 4_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            let set = try #require(
                try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[1]: "Cameron"], at: start))
            try await pass(store, id, [(0, 4_000, "a and b", 0)])
            #expect(try await store.undoChangeSet(set).state == .tombstone)
            #expect(try await textHit(store, token: "Cameron") == nil)
        }
    }

    /// A loop a speaker with lines joins into keeps its names, and a speaker outside it with no line goes.
    @Test func aLoopReachedFromHeardLinesStays() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(
                store, id,
                [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2), (3_000, 4_000, "d", 3)])
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.withWrite { db in
                for (from, to) in [(0, 1), (1, 2), (2, 1)] {
                    try db.execute(
                        sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[to], s[from]])
                }
            }
            // Only the first speaker is heard again; its chain reaches the loop of the second and third.
            try await pass(store, id, [(0, 4_000, "a b c d", 0)])
            #expect(Set(try await store.meetingSpeakers(id: id).map(\.id)) == Set(s[0...2]))
        }
    }

    /// Joins that loop (slice 2 writes `merged_into`; the schema only refuses a join to itself): once no line is
    /// left, cleanup takes the whole loop and its names, and the meeting's deletion still takes every row.
    @Test func aJoinLoopWithoutLinesIsRemovedByCleanup() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2)])
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.nameMeetingSpeakers(meetingID: id, names: [s[0]: "Jon", s[1]: "Cameron"], at: start)
            try await store.withWrite { db in
                try db.execute(sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[1], s[0]])
                try db.execute(sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[2], s[1]])
                try db.execute(sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[0], s[2]])
            }
            // Nobody is heard any more: the loop has no line, so cleanup ends and takes all three with their names.
            try await pass(store, id, [(5_000, 6_000, "later", nil)])
            #expect(try await store.meetingSpeakers(id: id).isEmpty)
            #expect(try await textHit(store, token: "Cameron") == nil)
            try await store.setMeetingState(id: id, .done)
            try await store.deleteMeetingNow(id: id)
            #expect(try await speakerCount(store) == 0)
            #expect(try await textHit(store, token: "Cameron") == nil)
        }
    }

    /// A chain of joins whose only lines are at its head: when those lines go, cleanup walks the whole chain.
    @Test func aJoinChainIsRemovedLinkByLink() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2)])
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.withWrite { db in
                try db.execute(sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[1], s[0]])
                try db.execute(sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?", arguments: [s[2], s[1]])
            }
            // Only s[0]'s line survives the Redo: s[1] and s[2] stay as its join targets.
            try await pass(store, id, [(0, 1_000, "a", nil)])
            #expect(Set(try await store.meetingSpeakers(id: id).map(\.id)) == Set(s))
            // Then nothing is heard: all three go.
            try await pass(store, id, [(4_000, 5_000, "x", nil)])
            #expect(try await store.meetingSpeakers(id: id).isEmpty)
        }
    }

    /// Indexes the service should never send: negative, sparse and huge. Ordinals stay 1...n in index order.
    @Test func hostileSpeakerIndexesGetOrdinalsInOrder() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(
                store, id,
                [(0, 1_000, "a", Int.max), (1_000, 2_000, "b", -5), (2_000, 3_000, "c", 7), (3_000, 4_000, "d", nil)])
            let speakers = try await store.meetingSpeakers(id: id)
            #expect(speakers.map(\.ordinal) == [1, 2, 3])
            let byText = Dictionary(
                uniqueKeysWithValues: try await store.meetingSegments(id: id).map { ($0.text, $0.speakerID) })
            let ordinal = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.ordinal) })
            #expect(byText["b"].flatMap { $0 }.flatMap { ordinal[$0] } == 1)
            #expect(byText["c"].flatMap { $0 }.flatMap { ordinal[$0] } == 2)
            #expect(byText["a"].flatMap { $0 }.flatMap { ordinal[$0] } == 3)
            #expect(byText["d"] == .some(nil))
        }
    }

    /// Both tracks separated (a meeting marked in person, then not): each track numbers its own speakers, and a
    /// Redo of one track leaves the other's speakers and names alone.
    @Test func aRedoOfOneTrackKeepsTheOtherTracksSpeakers() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 1_000, "room a", 0), (1_000, 2_000, "room b", 1)], track: .me)
            try await pass(store, id, [(2_000, 3_000, "call a", 0)])
            let all = try await store.meetingSpeakers(id: id)
            #expect(all.map(\.track) == [.me, .me, .others])
            #expect(all.map(\.ordinal) == [1, 2, 1])
            try await store.nameMeetingSpeakers(meetingID: id, names: [all[1].id: "Jon"], at: start)
            try await pass(store, id, [(2_000, 3_100, "Call a.", 0)])
            let after = try await store.meetingSpeakers(id: id)
            #expect(after.map(\.id) == all.map(\.id))
            #expect(after[1].name == "Jon")
        }
    }

    /// Trash during the speaker pass: the final commit is refused and adds no speaker.
    @Test func aCommitForATrashedMeetingAddsNoSpeaker() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .done)
            try await store.trashMeeting(id: id, at: start)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitFinalTranscript(
                    id: id, tracks: [.others: transcript([(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])])
            }
            #expect(try await speakerCount(store) == 0)
        }
    }

    /// Deleted for good during the pass: refused, nothing left.
    @Test func aCommitForADeletedMeetingAddsNoSpeaker() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .done)
            try await store.deleteMeetingNow(id: id)
            await #expect(throws: (any Error).self) {
                try await store.commitFinalTranscript(
                    id: id, tracks: [.others: transcript([(0, 1_000, "a", 0)])])
            }
            #expect(try await speakerCount(store) == 0)
        }
    }

    /// Redacted during the pass: the pass's speakers (which include the redacted voice) are refused with it.
    @Test func aCommitAfterARedactionAddsNoSpeaker() async throws {
        try await store { store in
            let id = try await finishedMeeting(
                store, at: start, seconds: 6, audioExpiresAt: start.addingTimeInterval(86_400))
            try await pass(store, id, [(100, 600, "keep", 0), (900, 1_100, "quillprivate", 1)])
            let before = try await store.meetingSpeakers(id: id).map(\.id)
            let generation = try #require(try await store.meeting(id: id)?.redactionGeneration)
            try await store.prepareFinalTranscript(id: id, language: nil)
            let line = try #require(try await store.meetingSegments(id: id).first { $0.text == "quillprivate" })
            try await store.redactMeetingSegment(meetingID: id, segmentID: line.id)
            await #expect(throws: StoreError.conflict) {
                try await store.commitFinalTranscript(
                    id: id,
                    tracks: [.others: transcript([(100, 600, "keep", 0), (900, 1_100, "quillprivate", 1)])],
                    redactionGeneration: generation)
            }
            #expect(try await store.meetingSpeakers(id: id).map(\.id) == [before[0]])
            #expect(try await textHit(store, token: "quillprivate") == nil)
        }
    }

    /// Names saved at once with a Redo: whatever order the store runs them in, every name sits on a speaker that
    /// still has lines, and no speaker is left without lines.
    @Test func savesRacingARedoLeaveNoOrphan() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 2_000, "a", 0), (2_000, 4_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<10 {
                    group.addTask {
                        _ = try? await store.nameMeetingSpeakers(
                            meetingID: id, names: [speakers[index % 2]: "Jon \(index)"], at: self.start)
                    }
                    group.addTask {
                        let lines: [(Int, Int, String, Int?)] =
                            index.isMultiple(of: 2)
                            ? [(0, 4_000, "all \(index)", 0)]
                            : [(0, 2_000, "a \(index)", 0), (2_000, 4_000, "b \(index)", 1)]
                        try? await self.pass(store, id, lines)
                    }
                }
            }
            let orphans = try await store.withDatabase { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(*) FROM meeting_speaker s WHERE NOT EXISTS (
                          SELECT 1 FROM transcript_segment t WHERE t.speaker_id = s.id)
                          AND NOT EXISTS (SELECT 1 FROM meeting_speaker j WHERE j.merged_into = s.id)
                        """) ?? -1
            }
            #expect(orphans == 0)
            let sound = try await store.withDatabase { db in
                try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
            }
            #expect(sound)
        }
    }

    /// The Undo of an Undo whose names all moved on writes a placeholder set; undoing that keeps the current name.
    @Test func undoOfAnEmptyUndoChangesNothing() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            let set = try #require(try await store.nameMeetingSpeakers(meetingID: id, names: [s[0]: "Jon"], at: start))
            try await store.nameMeetingSpeakers(meetingID: id, names: [s[0]: "Cameron"], at: start)
            let undone = try await store.undoChangeSet(set)
            #expect(undone.keptFields == [s[0]])
            let redo = try #require(undone.recordedChangeSetID)
            _ = try await store.undoChangeSet(redo)
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == ["Cameron", nil])
        }
    }

    /// The store applies the sheet's rule too (`MeetingSpeakerNames.storedName`): a name made only of invisible or
    /// bidi characters, and "Me", are stored as no name.
    @Test func theStoreClearsInvisibleAndReservedNames() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let s = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.nameMeetingSpeakers(
                meetingID: id, names: [s[0]: "\u{2060}\u{202E}", s[1]: "Me"], at: start)
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == [nil, nil])
        }
    }

    /// Tell Speakers Apart on a meeting in Trash is refused and leaves the flag off.
    @Test func consentIsRefusedInTrash() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .done)
            try await store.trashMeeting(id: id, at: start)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.prepareFinalTranscript(id: id, language: nil, comparesVoices: true)
            }
            let flag = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT compares_voices FROM meeting WHERE id = ?", arguments: [id])
            }
            #expect(flag == 0)
        }
    }

    /// A long meeting: 6,000 lines and 40 speakers map within a bound on Redo with shifted times.
    @Test func aLongRedoMapsQuickly() async throws {
        let old = (0..<6_000).map {
            MeetingSpeakerMap.OldLine(
                startMs: $0 * 2_000, endMs: $0 * 2_000 + 1_900, speakerID: "s\($0 % 40)", moved: $0 % 97 == 0)
        }
        // One line spans the whole meeting, the worst case for the reach index.
        let spanning = [MeetingSpeakerMap.OldLine(startMs: 0, endMs: 12_000_000, speakerID: "s0", moved: false)]
        let new = (0..<6_000).map {
            MeetingSpeakerMap.NewLine(startMs: $0 * 2_000 + 50, endMs: $0 * 2_000 + 1_950, speaker: ($0 + 3) % 40)
        }
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = MeetingSpeakerMap.assign(
                old: spanning + old, new: new,
                ordinals: Dictionary(uniqueKeysWithValues: (0..<40).map { ("s\($0)", $0 + 1) }))
        }
        #expect(elapsed < .seconds(5))
    }

    /// An earlier library with a meeting in Trash and a finished one: after the upgrade, a pass, a delete and the
    /// 30 day purge run through the new triggers, and the file stays sound.
    @Test func aPopulatedUpgradeSurvivesDeleteAndPurge() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let identifiers = try LocalStore.migrationPlan().migrations
        let index = try #require(identifiers.firstIndex { $0.hasSuffix("-meeting-speakers") })
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: identifiers[index - 1])
        try await old.open()
        let kept = try await finishedMeeting(old, at: start, seconds: 2, state: .processing)
        try await old.replaceSegments(
            meetingID: kept, track: .others, with: [.init(startMs: 0, endMs: 900, text: "kept words")],
            engine: "ultra", ms: 1)
        try await old.setMeetingState(id: kept, .done)
        let trashed = try await finishedMeeting(old, at: start, seconds: 2, state: .done)
        try await old.trashMeeting(id: trashed, at: start)
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.meeting(id: trashed)?.comparesVoices == false)
        try await store.prepareFinalTranscript(id: kept, language: nil)
        try await store.commitFinalTranscript(
            id: kept, tracks: [.others: transcript([(0, 500, "Kept", 0), (500, 900, "words", 1)])])
        let speakers = try await store.meetingSpeakers(id: kept).map(\.id)
        #expect(speakers.count == 2)
        try await store.nameMeetingSpeakers(meetingID: kept, names: [speakers[1]: "Quilljon"], at: start)
        try await store.deleteMeetingNow(id: kept)
        try await store.runRetention(at: start.addingTimeInterval(31 * 86_400))
        #expect(try await store.meeting(id: trashed) == nil)
        #expect(try await speakerCount(store) == 0)
        #expect(try await textHit(store, token: "Quilljon") == nil)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        let sound = try await reopened.withDatabase { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
                && Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
        }
        #expect(sound)
        await reopened.close()
    }

    /// Integrity on the same store, without reopening it, after speakers, a name, a Redo and a redaction; and the
    /// same steps without speakers, to tell a speaker problem from the pooled reader the builder named.
    @Test(arguments: [true, false])
    func integrityHoldsWithoutReopening(_ speakers: Bool) async throws {
        try await store { store in
            let id = try await finishedMeeting(
                store, at: start, seconds: 6, audioExpiresAt: start.addingTimeInterval(86_400))
            let first: Int? = speakers ? 0 : nil
            let second: Int? = speakers ? 1 : nil
            try await pass(store, id, [(100, 600, "quarterly pineapple", first), (900, 1_100, "lychee", second)])
            if speakers {
                let s = try await store.meetingSpeakers(id: id).map(\.id)
                try await store.nameMeetingSpeakers(meetingID: id, names: [s[1]: "Jon"], at: start)
            }
            try await pass(store, id, [(100, 650, "Quarterly pineapple.", first), (900, 1_150, "Lychee.", second)])
            let line = try #require(try await store.meetingSegments(id: id).first { $0.text == "Lychee." })
            try await store.redactMeetingSegment(meetingID: id, segmentID: line.id)
            let check = try await store.withWrite { db in
                try String.fetchAll(db, sql: "PRAGMA integrity_check")
            }
            #expect(check == ["ok"])
        }
    }
}
