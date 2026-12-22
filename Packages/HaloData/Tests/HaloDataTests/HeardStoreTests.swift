import CryptoKit
import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// What Always-on heard, as the store keeps it (add-always-on D2, D6.8, D7).
@Suite struct HeardStoreTests {
    private func withStore(_ body: (StoreFixture, LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(fixture, store)
        await store.close()
    }

    private func audio(_ store: LocalStore, _ id: String) async throws -> [[Float]] {
        var pieces: [[Float]] = []
        for recording in try #require(try await store.meeting(id: id)).recordings {
            pieces.append(try await store.readSamples(recordingID: recording.id))
        }
        return pieces
    }

    private func silenced(_ samples: [Float], _ range: Range<Int>) -> [Float] {
        var samples = samples
        for index in range.clamped(to: 0..<samples.count) { samples[index] = 0 }
        return pcm16(samples)
    }

    private func recordingFiles(_ fixture: StoreFixture) -> [String] {
        ["Audio", "Staging"].flatMap { regularFiles(under: fixture.root.appending(path: $0)) }.map(\.lastPathComponent)
            .sorted()
    }

    private func markers(_ store: LocalStore) async throws -> Int {
        try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM heard_zero_pending") ?? -1 }
    }

    /// The library as a finish that could not move the piece's file leaves it: no frame count, so a pass skips the piece.
    private func unfinish(_ piece: String, _ fixture: StoreFixture, _ store: LocalStore) async throws {
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: "Audio/\(piece).haloaudio"),
            to: fixture.root.appending(path: "Staging/\(piece).haloaudio"))
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE recording SET frame_count = 0, relative_path = ? WHERE id = ?",
                arguments: ["Staging/\(piece).haloaudio", piece])
        }
    }

    /// An ended conversation of 2 s and, 10 s in, 3 s more, whose pass wrote `words` and skipped the second piece.
    private func skippedPiece(
        _ fixture: StoreFixture, _ store: LocalStore, words: [(start: Int, end: Int, text: String)]
    ) async throws -> String {
        let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        try await heardPiece(store, id, samples: sineSamples(2 * 16_000))
        try await heardPiece(store, id, at: 10, samples: rampSamples(3 * 16_000))
        try await store.finishHeard(id: id, endedAt: Date())
        try await unfinish(try #require(try await store.meeting(id: id)?.recordings.last?.id), fixture, store)
        try await heardWords(store, id, words)
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .done && record.recordings.map(\.frameCount) == [2, 0])
        return id
    }

    // MARK: A conversation

    @Test func twoPiecesWithAGapBecomeOneMixedConversation() async throws {
        try await withStore { fixture, store in
            let start = try meetingDate("2026-12-01T14:00:00Z")
            let expires = start.addingTimeInterval(90 * 86_400)
            let id = try await store.createHeard(startedAt: start, language: "de", textExpiresAt: expires)
            try await heardPiece(store, id, samples: sineSamples(2 * 16_000), createdAt: start)
            try await heardPiece(store, id, at: 10, samples: rampSamples(3 * 16_000), createdAt: start)
            try await store.finishHeard(id: id, endedAt: start.addingTimeInterval(13))

            var record = try #require(try await store.meeting(id: id))
            #expect(record.origin == .heard && record.state == .processing && record.inPerson)
            #expect(record.title == nil && record.sourceApp == nil && !record.comparesVoices)
            #expect(record.language == "de" && record.startedAt == start && record.durationMs == 13_000)
            #expect(record.heardExpiresAt == expires && record.endedAt == start.addingTimeInterval(13))
            #expect(record.recordings.map(\.startOffsetMs) == [0, 10_000])
            #expect(record.recordings.map(\.track) == [.me, .me])
            #expect(try await audio(store, id) == [pcm16(sineSamples(32_000)), pcm16(rampSamples(48_000))])

            // In person or not, nothing heard is ever first-party.
            _ = try await store.setInPerson(id: id, false, at: start)
            try await heardWords(store, id, [(0, 900, "pineapple harvest"), (10_500, 12_000, "blueberry market")])
            record = try #require(try await store.meeting(id: id))
            #expect(record.state == .done)
            let segments = try await store.meetingSegments(id: id)
            #expect(segments.count == 2 && segments.allSatisfy { $0.taint == .mixed })
        }
    }

    @Test func finishingNeedsAConversationThatRecords() async throws {
        try await withStore { _, store in
            let meeting = try await startMeeting(store)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.finishHeard(id: meeting, endedAt: Date())
            }
            #expect(try await store.meeting(id: meeting)?.state == .recording)
            // No piece reached the disk, so there is no length to store.
            let empty = try await store.createHeard(startedAt: Date(), language: nil, textExpiresAt: nil)
            try await store.finishHeard(id: empty, endedAt: Date())
            #expect(try await store.meeting(id: empty)?.durationMs == nil)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.finishHeard(id: empty, endedAt: Date())
            }
        }
    }

    @Test func dictationSpansAreKeptAsTheirUnion() async throws {
        try await withStore { _, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            func spans() async throws -> [Range<Int>] {
                try #require(try await store.meeting(id: id)).spans.map {
                    #expect($0.reason == .dictation && $0.track == .me)
                    return $0.startMs..<$0.endMs
                }
            }
            try await store.addHeardDictation(id: id, samples: 16_000..<32_000)
            try await store.addHeardDictation(id: id, samples: 16_000..<32_000)
            #expect(try await spans() == [1_000..<2_000])
            try await store.addHeardDictation(id: id, samples: 80_000..<96_000)
            try await store.addHeardDictation(id: id, samples: 24_000..<48_001)
            #expect(try await spans() == [1_000..<3_001, 5_000..<6_000])
            try await store.addHeardDictation(id: id, samples: 0..<160_000)
            #expect(try await spans() == [0..<10_000])
            // Nothing to mark, and nowhere to mark it.
            try await store.addHeardDictation(id: id, samples: 5..<5)
            let meeting = try await startMeeting(store)
            try await store.addHeardDictation(id: meeting, samples: 0..<16_000)
            try await store.addHeardDictation(id: "gone", samples: 0..<16_000)
            #expect(try await spans() == [0..<10_000])
            #expect(try await store.meeting(id: meeting)?.spans.isEmpty == true)
        }
    }

    // MARK: Late zeros

    @Test func aZeroInAnOpenPieceMovesTheJournalToANewKeyAndRecordingGoesOn() async throws {
        try await withStore { fixture, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            let input = rampSamples(5 * 16_000)
            try await heardPiece(store, id, samples: Array(input.prefix(3 * 16_000)), finish: false)
            let before = try #require(try await store.meeting(id: id)?.recordings.first)
            let file = fixture.root.appending(path: "Staging/\(before.id).haloaudio")
            let old = try Data(contentsOf: file)
            let oldKey = try #require(try await wrappedKey(store, recordingID: before.id))

            // From the middle of the first second into the last sealed one.
            try await store.zeroHeard(id: id, samples: 8_000..<40_000)

            let after = try #require(try await store.meeting(id: id)?.recordings.first)
            #expect(after.id != before.id && after.frameCount == 0)
            #expect(try await store.meeting(id: id)?.state == .recording)
            let replaced = try Data(contentsOf: fixture.root.appending(path: "Staging/\(after.id).haloaudio"))
            #expect(replaced.count == old.count)
            #expect(replaced[36..<40] != old[36..<40], "the nonce prefix is new")
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(recordingFiles(fixture) == ["\(after.id).haloaudio"])
            let audioKey = try #require(await fixture.keys.audioKey())
            let newKey = try unwrapFileKey(
                try #require(try await wrappedKey(store, recordingID: after.id)), audioKey: audioKey)
            #expect(newKey != (try unwrapFileKey(oldKey, audioKey: audioKey)))
            #expect(!contains(oldKey, in: try await decryptedPages(store)))
            #expect(try Data(contentsOf: fixture.root.appending(path: "halo.db-wal")).isEmpty)
            #expect(try await markers(store) == 0)

            try await store.appendMeetingAudio(id: id, track: .me, samples: Array(input.suffix(2 * 16_000)))
            try await store.finishMeetingJournal(id: id, track: .me)
            #expect(try await audio(store, id) == [silenced(input, 8_000..<40_000)])
            #expect(try await store.meeting(id: id)?.recordings.first?.frameCount == 5)
        }
    }

    /// Samples that are not sealed yet are silenced where they wait, in the same call as the sealed ones.
    @Test func aZeroReachesTheUnsealedTail() async throws {
        try await withStore { _, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            let input = rampSamples(24_000)
            try await heardPiece(store, id, samples: input, finish: false)
            try await store.zeroHeard(id: id, samples: 20_000..<22_000)
            try await store.zeroHeard(id: id, samples: 15_000..<17_000)
            // Past everything written: nothing to change, and nothing lost.
            try await store.zeroHeard(id: id, samples: 400_000..<500_000)
            try await store.finishMeetingJournal(id: id, track: .me)
            var expected = input
            for index in 20_000..<22_000 { expected[index] = 0 }
            for index in 15_000..<17_000 { expected[index] = 0 }
            #expect(try await audio(store, id) == [pcm16(expected)])
        }
    }

    @Test func aZeroOnAnEndedConversationCoversEveryPieceItTouchesAndMayRepeat() async throws {
        try await withStore { fixture, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            let first = sineSamples(3 * 16_000)
            let second = rampSamples(3 * 16_000)
            let third = sineSamples(16_000)
            try await heardPiece(store, id, samples: first)
            try await heardPiece(store, id, at: 10, samples: second)
            try await heardPiece(store, id, at: 20, samples: third)
            try await store.finishHeard(id: id, endedAt: Date())
            let before = try #require(try await store.meeting(id: id)).recordings
            for _ in 0..<2 {
                // The last second of the first piece, the gap, and the first half second of the next.
                try await store.zeroHeard(id: id, samples: 32_000..<168_000)
                #expect(
                    try await audio(store, id) == [
                        silenced(first, 32_000..<48_000), silenced(second, 0..<8_000), pcm16(third),
                    ])
            }
            let after = try #require(try await store.meeting(id: id)).recordings
            #expect(after.map(\.startOffsetMs) == before.map(\.startOffsetMs))
            #expect(after[0].id != before[0].id && after[1].id != before[1].id && after[2].id == before[2].id)
            for recording in before.prefix(2) { #expect(try await wrappedKey(store, recordingID: recording.id) == nil) }
            #expect(recordingFiles(fixture) == after.map { "\($0.id).haloaudio" }.sorted())
        }
    }

    /// The library as a crash leaves it at each step of a zero, opened again: silence there, never the range.
    @Test(arguments: [HeardZeroStep.marked, .resealed], [false, true])
    func aCrashDuringAZeroNeverBringsTheRangeBack(step: HeardZeroStep, ended: Bool) async throws {
        try await withStore { fixture, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            let input = rampSamples(3 * 16_000)
            try await heardPiece(store, id, samples: input, finish: ended)
            if ended { try await store.finishHeard(id: id, endedAt: Date()) }
            let crashed = StoreFixture()
            defer { crashed.remove() }
            await store.setHeardZeroStep { reached in
                guard reached == step else { return }
                try FileManager.default.createDirectory(
                    at: crashed.root.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fixture.root, to: crashed.root)
            }
            try await store.zeroHeard(id: id, samples: 8_000..<24_000)

            let reopened = LocalStore(root: crashed.root, keys: fixture.keys)
            try await reopened.open()
            #expect(try await markers(reopened) == 0)
            let record = try #require(try await reopened.meeting(id: id))
            #expect(record.state == .processing && record.durationMs == 3_000)
            #expect(record.redactionGeneration == 1)
            #expect(record.recordings.map(\.frameCount) == [3])
            #expect(try await audio(reopened, id) == [silenced(input, 8_000..<24_000)])
            #expect(recordingFiles(crashed) == record.recordings.map { "\($0.id).haloaudio" })
            await reopened.close()
        }
    }

    @Test func aCrashAfterAZeroRecoversSilence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        let input = rampSamples(4 * 16_000)
        try await heardPiece(store, id, samples: Array(input.prefix(48_000)), finish: false)
        try await store.zeroHeard(id: id, samples: 16_000..<32_000)
        try await store.appendMeetingAudio(id: id, track: .me, samples: Array(input.suffix(16_000)))
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await audio(reopened, id) == [silenced(input, 16_000..<32_000)])
        await reopened.close()
    }

    /// A range that cannot be sealed again at the next open costs the conversation its audio, not the promise.
    @Test func aMarkerOnAnUnreadablePieceLeavesNoAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        try await heardPiece(store, id, samples: rampSamples(3 * 16_000), finish: false)
        let kept = try await finishedHeard(store, words: "raspberry")
        let piece = try #require(try await store.meeting(id: id)?.recordings.first?.id)
        try await store.withWrite { db in
            try db.execute(sql: "INSERT INTO heard_zero_pending VALUES (?, 0, 16000)", arguments: [id])
        }
        await store.close()
        try flipByte(fixture.root.appending(path: "Staging/\(piece).haloaudio"), at: AudioFile.headerLength + 20)

        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.meeting(id: id))
        #expect(record.recordings.isEmpty && record.state == .processing)
        #expect(try await markers(reopened) == 0)
        let other = try #require(try await reopened.meeting(id: kept)?.recordings.first?.id)
        #expect(recordingFiles(fixture) == ["\(other).haloaudio"])
        await reopened.close()
    }

    @Test(arguments: [false, true]) func aFailedZeroLeavesTheRowAndNoReadableAudio(ended: Bool) async throws {
        try await withStore { fixture, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            try await heardPiece(store, id, samples: sineSamples(16_000))
            try await heardPiece(store, id, at: 5, samples: rampSamples(2 * 16_000), finish: ended)
            if ended {
                try await store.finishHeard(id: id, endedAt: Date())
                try await heardWords(store, id, [(5_000, 5_900, "cloudberry"), (6_200, 6_900, "gooseberry")])
            }
            let keys = try await store.withDatabase {
                try Data.fetchAll($0, sql: "SELECT wrapped_file_key FROM recording")
            }
            await store.setHeardZeroStep { step in if step == .resealed { throw StoreError.diskFull } }
            await #expect(throws: StoreError.diskFull) {
                try await store.zeroHeard(id: id, samples: 80_000..<95_000)
            }
            await store.setHeardZeroStep(nil)

            let record = try #require(try await store.meeting(id: id))
            #expect(record.recordings.isEmpty && record.redactionGeneration == 1)
            #expect(record.state == (ended ? .done : .recording))
            #expect(recordingFiles(fixture).isEmpty)
            let pages = try await decryptedPages(store)
            for key in keys { #expect(!contains(key, in: pages)) }
            #expect(try await markers(store) == 0)
            #expect(try await store.meetingSegments(id: id).map(\.text) == (ended ? ["gooseberry"] : []))
            if !ended {
                await #expect(throws: StoreError.invalidJournal) {
                    try await store.appendMeetingAudio(id: id, track: .me, samples: sineSamples(16_000))
                }
                // The recorder's ends still settle the row, so its pass can run and find nothing.
                try await store.finishHeard(id: id, endedAt: Date())
            }
        }
    }

    /// Neither the silent copy nor the commit that drops the audio went through, as on a full disk: the files are
    /// unlinked all the same, and the next open settles the rows from the marker.
    @Test func aZeroThatCannotEvenDropTheAudioUnlinksIt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedHeard(store, seconds: 2)
        try await store.withWrite { db in
            try db.execute(
                sql: "CREATE TRIGGER full BEFORE DELETE ON recording BEGIN SELECT RAISE(ABORT, 'full'); END")
        }
        await store.setHeardZeroStep { step in if step == .resealed { throw StoreError.diskFull } }
        await #expect(throws: StoreError.diskFull) { try await store.zeroHeard(id: id, samples: 0..<16_000) }
        #expect(recordingFiles(fixture).isEmpty)
        #expect(try await markers(store) == 1)
        #expect(try await store.meeting(id: id)?.recordings.count == 1)
        try await store.withWrite { try $0.execute(sql: "DROP TRIGGER full") }
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await markers(reopened) == 0)
        let record = try #require(try await reopened.meeting(id: id))
        #expect(record.recordings.isEmpty && record.redactionGeneration == 1 && record.state == .processing)
        await reopened.close()
    }

    /// Not even the marker fits. No audio is left to read, but nothing remembers the range: the row goes at the audio's
    /// limit, and the words stay until the zero is repeated.
    @Test func aZeroWithoutRoomForItsMarkerIsNotSettledAtTheNextOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let limit = Date(timeIntervalSinceNow: 86_400)
        let id = try await finishedHeard(store, seconds: 3, audioExpiresAt: limit)
        try await heardWords(store, id, [(0, 900, "cloudberry"), (2_000, 2_900, "salmonberry")])
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER full_marker BEFORE INSERT ON heard_zero_pending
                      BEGIN SELECT RAISE(ABORT, 'full'); END;
                    CREATE TRIGGER full_drop BEFORE DELETE ON recording BEGIN SELECT RAISE(ABORT, 'full'); END;
                    """)
        }
        await #expect(throws: (any Error).self) { try await store.zeroHeard(id: id, samples: 0..<16_000) }
        #expect(recordingFiles(fixture).isEmpty)
        #expect(try await markers(store) == 0)
        try await store.withWrite { try $0.execute(sql: "DROP TRIGGER full_marker; DROP TRIGGER full_drop") }
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meeting(id: id)?.recordings.count == 1)
        await #expect(throws: (any Error).self) { try await audio(reopened, id) }
        try await reopened.runRetention(at: limit)
        #expect(try await reopened.meeting(id: id)?.recordings.isEmpty == true)
        #expect(try await reopened.meetingSegments(id: id).map(\.text) == ["cloudberry", "salmonberry"])
        try await reopened.zeroHeard(id: id, samples: 0..<16_000)
        #expect(try await reopened.meetingSegments(id: id).map(\.text) == ["salmonberry"])
        await reopened.close()
    }

    /// The disk filled up in the middle of a frame, so the piece's journal failed before the late zero came.
    @Test func aZeroAfterAFailedWriteStillSilencesTheFramesThatLanded() async throws {
        try await withStore { fixture, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            let input = rampSamples(3 * 16_000)
            try await heardPiece(store, id, samples: Array(input.prefix(32_000)), finish: false)
            await store.failNextFrameHalfway()
            await #expect(throws: StoreError.diskFull) {
                try await store.appendMeetingAudio(id: id, track: .me, samples: Array(input.suffix(16_000)))
            }
            try await store.zeroHeard(id: id, samples: 8_000..<16_000)
            try await store.finishMeetingJournal(id: id, track: .me)
            #expect(try await audio(store, id) == [silenced(Array(input.prefix(32_000)), 8_000..<16_000)])
            #expect(recordingFiles(fixture).count == 1)
        }
    }

    /// A piece whose finish could not move its file has no frame count until something salvages it.
    @Test func aZeroSalvagesAPieceThatWasNeverFinished() async throws {
        try await withStore { fixture, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            let input = rampSamples(2 * 16_000)
            try await heardPiece(store, id, samples: input)
            let piece = try #require(try await store.meeting(id: id)?.recordings.first?.id)
            try await unfinish(piece, fixture, store)
            try await store.zeroHeard(id: id, samples: 0..<16_000)
            #expect(try await audio(store, id) == [silenced(input, 0..<16_000)])
        }
    }

    /// The pass skipped a piece and wrote `done`. A zero that brings the piece back makes the conversation wait for a
    /// pass again, wherever the range is, so nothing discards audio that no pass has read.
    @Test func aZeroThatBringsBackASkippedPieceLeavesItForAPass() async throws {
        try await withStore { fixture, store in
            let id = try await skippedPiece(fixture, store, words: [])
            #expect(try await store.discardHeard(id: id) == false)
            try await store.zeroHeard(id: id, samples: 0..<16_000)
            let record = try #require(try await store.meeting(id: id))
            #expect(record.state == .processing && record.recordings.map(\.frameCount) == [2, 3])
            #expect(try await store.discardHeard(id: id) == false)
            #expect(try await audio(store, id).last == pcm16(rampSamples(3 * 16_000)))
            #expect(try await store.heardIDs(in: [.processing]) == [id])

            // The pass read all of it and found nothing. A zero with no piece to bring back changes no state.
            try await heardWords(store, id, [])
            try await store.zeroHeard(id: id, samples: 0..<16_000)
            #expect(try await store.meeting(id: id)?.state == .done)
            #expect(try await store.discardHeard(id: id))
            #expect(recordingFiles(fixture).isEmpty)
        }
    }

    /// The same piece after the next open, with no zero, with one, and with one that a crash cut off at each step.
    @Test(arguments: [(false, nil), (true, nil), (true, .marked), (true, .resealed)] as [(Bool, HeardZeroStep?)])
    func aSkippedPieceWaitsForAPassAfterTheNextOpen(zero: Bool, crash: HeardZeroStep?) async throws {
        try await withStore { fixture, store in
            let id = try await skippedPiece(fixture, store, words: [(1_200, 1_900, "huckleberry")])
            let left = StoreFixture()
            defer { left.remove() }
            @Sendable func copy() throws {
                try FileManager.default.createDirectory(
                    at: left.root.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fixture.root, to: left.root)
            }
            await store.setHeardZeroStep { if $0 == crash { try copy() } }
            if zero { try await store.zeroHeard(id: id, samples: 0..<8_000) }
            if crash == nil { try copy() }

            let reopened = LocalStore(root: left.root, keys: fixture.keys)
            try await reopened.open()
            let record = try #require(try await reopened.meeting(id: id))
            #expect(record.state == .processing && record.recordings.map(\.frameCount) == [2, 3])
            #expect(try await reopened.meetingSegments(id: id).map(\.text) == ["huckleberry"])
            await reopened.close()
        }
    }

    /// The frame count and the state are one commit: with the piece back and the state still `done`, no later open
    /// would look at it again.
    @Test func aSkippedPieceNeverComesBackWithoutItsPass() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        var store = fixture.store()
        try await store.open()
        let id = try await skippedPiece(fixture, store, words: [])
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER no_pass BEFORE UPDATE OF state ON meeting WHEN NEW.state = 'processing'
                      BEGIN SELECT RAISE(ABORT, 'full'); END;
                    """)
        }
        await store.close()
        store = fixture.store()
        try await store.open()
        #expect(try await store.meeting(id: id)?.recordings.map(\.frameCount) == [2, 0])
        try await store.withWrite { try $0.execute(sql: "DROP TRIGGER no_pass") }
        await store.close()
        store = fixture.store()
        try await store.open()
        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .processing && record.recordings.map(\.frameCount) == [2, 3])
        await store.close()
    }

    @Test func aZeroWorksInTrashAndIgnoresWhatIsGone() async throws {
        try await withStore { _, store in
            let id = try await finishedHeard(store, seconds: 2, words: "elderberry")
            try await store.trashMeeting(id: id, at: Date())
            try await store.zeroHeard(id: id, samples: 0..<16_000)
            _ = try await store.restoreMeeting(id: id, at: Date())
            #expect(try await audio(store, id) == [silenced(sineSamples(32_000), 0..<16_000)])
            #expect(try await store.meetingSegments(id: id).isEmpty)

            try await store.deleteMeetingNow(id: id)
            try await store.zeroHeard(id: id, samples: 0..<16_000)
            #expect(try await store.meeting(id: id) == nil)

            let meeting = try await finishedMeeting(store, at: Date())
            let kept = try #require(try await store.meeting(id: meeting))
            await #expect(throws: StoreError.invalidJournal) {
                try await store.zeroHeard(id: meeting, samples: 0..<16_000)
            }
            #expect(try await store.meeting(id: meeting) == kept)
        }
    }

    /// The pass read the old audio, so its words are refused; the next pass keeps the words beside the silence.
    @Test func aZeroDuringATranscriptionLeavesNoWordFromTheRange() async throws {
        try await withStore { _, store in
            let id = try await finishedHeard(store, seconds: 3)
            let generation = try #require(try await store.meeting(id: id)).redactionGeneration
            try await store.zeroHeard(id: id, samples: 16_000..<32_000)
            await #expect(throws: StoreError.conflict) {
                try await heardWords(store, id, [(0, 2_900, "one secret three")], redactionGeneration: generation)
            }
            await #expect(throws: StoreError.conflict) {
                try await store.markFinalDone(id: id, redactionGeneration: generation)
            }
            await #expect(throws: (any Error).self) {
                try await store.markFinalFailed(id: id, stoppedMs: 0, redactionGeneration: generation)
            }
            #expect(try await store.meetingSegments(id: id).isEmpty)
            #expect(try await store.heardIDs(in: [.processing, .interrupted]) == [id])

            // Its lines may touch the silent range: nothing in them can come from it.
            try await heardWords(store, id, [(0, 1_100, "one"), (1_900, 2_900, "three")])
            #expect(try await store.meetingSegments(id: id).map(\.text) == ["one", "three"])
        }
    }

    @Test func aZeroRemovesOnlyTheWordsItTouches() async throws {
        try await withStore { _, store in
            let id = try await finishedHeard(store, seconds: 3)
            try await heardWords(
                store, id, [(0, 900, "blackcurrant"), (1_000, 1_900, "loganberry"), (2_000, 2_900, "whitecurrant")])
            // One sample into the second line's last millisecond.
            try await store.zeroHeard(id: id, samples: (1_899 * 16)..<(1_899 * 16 + 1))
            #expect(try await store.meetingSegments(id: id).map(\.text) == ["blackcurrant", "whitecurrant"])
            #expect(try await textHit(store, token: "loganberry") == nil)
            #expect(!contains(Data("loganberry".utf8), in: try await decryptedPages(store)))
            #expect(try await store.meeting(id: id)?.state == .done)
        }
    }

    @Test func aZeroTakesTheMemoryMadeFromItsRange() async throws {
        try await withStore { _, store in
            let id = try await finishedHeard(store, seconds: 3)
            try await heardWords(store, id, [(0, 900, "Harbor opens in May"), (2_000, 2_900, "Docks are full")])
            func remember(_ text: String, from start: Int) async throws -> String {
                let block = try #require(
                    try await store.withDatabase {
                        try String.fetchOne(
                            $0, sql: "SELECT id FROM transcript_block WHERE start_ms = ?", arguments: [start])
                    })
                return try await store.save(text, from: .taken(MemoryItem(.meeting, id: id, blockID: block)))
            }
            let gone = try await remember("Harbor opens in May", from: 0)
            let kept = try await remember("Docks are full", from: 2_000)
            #expect(Set(try await store.memories().map(\.memoryID)) == [gone, kept])
            try await store.zeroHeard(id: id, samples: 0..<8_000)
            #expect(try await store.memories().map(\.memoryID) == [kept])
        }
    }

    @Test func aCancelledCallerStillGetsItsZero() async throws {
        try await withStore { _, store in
            let id = try await finishedHeard(store, seconds: 2)
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await store.zeroHeard(id: id, samples: 0..<16_000)
            }
            try await task.value
            #expect(try await audio(store, id) == [silenced(sineSamples(32_000), 0..<16_000)])
        }
    }

    // MARK: A pass written again

    /// Two pieces, "first" and "last", written whole. The first one's audio is then past its limit and the words are not.
    private func halfExpired(_ store: LocalStore) async throws -> (id: String, before: MeetingRecord) {
        let began = Date(timeIntervalSinceNow: -70 * 60)
        let id = try await store.createHeard(
            startedAt: began, language: "en", textExpiresAt: began.addingTimeInterval(90 * 86_400))
        for minute in [0, 45] {
            let at = began.addingTimeInterval(TimeInterval(minute * 60))
            try await heardPiece(
                store, id, at: minute * 60, samples: sineSamples(2 * 16_000), createdAt: at,
                audioExpiresAt: at.addingTimeInterval(3_600))
        }
        try await store.finishHeard(id: id, endedAt: began.addingTimeInterval(50 * 60))
        let before = try #require(try await store.meeting(id: id))
        #expect(before.recordings.count == 2)
        // Its commit sweeps the audio that is due.
        try await heardWords(store, id, [(100, 900, "first"), (2_700_100, 2_700_900, "last")])
        let after = try #require(try await store.meeting(id: id))
        #expect(after.recordings.map(\.startOffsetMs) == [2_700_000] && after.state == .done)
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["first", "last"])
        return (id, before)
    }

    /// Redo, and the pass a late zero asks for, hear only the piece that is left. The words of the other one keep their
    /// own limit, and a conversation that has them is never discarded for a rest without words.
    @Test(arguments: [false, true]) func aPassWrittenAgainKeepsTheWordsWhoseAudioExpired(zero: Bool) async throws {
        try await withStore { _, store in
            let id = try await halfExpired(store).id
            let first = try #require(try await store.meetingSegments(id: id).first)
            if zero {
                let start = 2_700_000 * 16
                try await store.zeroHeard(id: id, samples: (start + 1_600)..<(start + 3_200))
                #expect(try await store.meetingSegments(id: id).map(\.text) == ["first"])
            }
            try await store.prepareFinalTranscript(id: id, language: nil)
            try await heardWords(store, id, [(2_700_300, 2_700_900, "last again")])
            #expect(try await store.meetingSegments(id: id).map(\.text) == ["first", "last again"])
            #expect(try await textHit(store, token: "first") != nil)
            try await store.prepareFinalTranscript(id: id, language: nil)
            try await heardWords(store, id, [])
            #expect(try await store.meetingSegments(id: id) == [first])
            #expect(try await store.transcriptBlockParts(meetingID: id, blockID: first.id) == [first.id])
            #expect(try await store.discardHeard(id: id) == false)
        }
    }

    /// The audio expired after the pass had read it: its words replace the old ones there too, and none stands twice.
    @Test func aPassThatReadThePieceBeforeItExpiredReplacesItsWords() async throws {
        try await withStore { _, store in
            let (id, before) = try await halfExpired(store)
            try await heardWords(
                store, id, [(200, 950, "first again"), (2_700_100, 2_700_900, "last again")], read: before.recordings)
            let lines = try await store.meetingSegments(id: id).map(\.text)
            #expect(lines == ["first again", "last again"])
        }
    }

    /// Pieces that touch: a line that began in the expired one stays whole. A line timed a moment before the piece that
    /// is left belongs to it, so a third pass does not repeat it.
    @Test func aLineAcrossTwoPiecesStaysWhenTheFirstExpires() async throws {
        try await withStore { _, store in
            let began = Date(timeIntervalSinceNow: -3_601)
            let id = try await store.createHeard(startedAt: began, language: "en", textExpiresAt: nil)
            for second in [0, 2] {
                let at = began.addingTimeInterval(TimeInterval(second))
                try await heardPiece(
                    store, id, at: second, samples: sineSamples(2 * 16_000), createdAt: at,
                    audioExpiresAt: second == 0 ? at.addingTimeInterval(3_600) : nil)
            }
            try await store.finishHeard(id: id, endedAt: began.addingTimeInterval(4))
            try await heardWords(store, id, [(100, 900, "one"), (1_500, 2_400, "two three"), (2_600, 3_900, "four")])
            try await store.runRetention(at: Date())
            #expect(try await store.meeting(id: id)?.recordings.map(\.startOffsetMs) == [2_000])
            for _ in 0..<3 {
                try await heardWords(store, id, [(1_920, 2_400, "three"), (2_600, 3_900, "four")])
                #expect(try await store.meetingSegments(id: id).map(\.text) == ["one", "two three", "three", "four"])
            }
        }
    }

    /// What a memory was taken from is found again when a pass replaces only one of its two lines.
    @Test func aBlockAcrossAKeptLineAndANewOneIsFoundAgain() async throws {
        try await withStore { _, store in
            let began = Date()
            let limit = began.addingTimeInterval(3_600)
            let id = try await store.createHeard(startedAt: began, language: "en", textExpiresAt: nil)
            for second in [0, 2] {
                try await heardPiece(
                    store, id, at: second, samples: sineSamples(2 * 16_000), createdAt: began,
                    audioExpiresAt: second == 0 ? limit : nil)
            }
            try await store.finishHeard(id: id, endedAt: began.addingTimeInterval(4))
            try await heardWords(store, id, [(100, 3_900, "alpha beta")])
            let block = try #require(try await store.meetingSegments(id: id).first?.id)
            func parts() async throws -> [String] {
                let lines = try await store.meetingSegments(id: id)
                return try await store.transcriptBlockParts(meetingID: id, blockID: block).map { part in
                    lines.first { $0.id == part }?.text ?? "gone"
                }
            }
            try await heardWords(store, id, [(100, 1_700, "alpha"), (2_100, 3_900, "beta")])
            #expect(try await parts() == ["alpha", "beta"])
            try await store.runRetention(at: limit)
            try await heardWords(store, id, [(2_150, 3_900, "beta")])
            #expect(try await store.meetingSegments(id: id).map(\.startMs) == [100, 2_150])
            #expect(try await parts() == ["alpha", "beta"])
        }
    }

    /// The last piece's finish could not move its file, so the length ended before it until something brought it back.
    @Test(arguments: [true, false]) func theLengthCoversAPieceThatCameBack(zero: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        var store = fixture.store()
        try await store.open()
        let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        try await heardPiece(store, id, samples: sineSamples(2 * 16_000))
        try await heardPiece(store, id, at: 10, samples: sineSamples(2 * 16_000))
        try await unfinish(try #require(try await store.meeting(id: id)?.recordings.last?.id), fixture, store)
        try await store.finishHeard(id: id, endedAt: Date())
        try await heardWords(store, id, [])
        #expect(try await store.meeting(id: id)?.durationMs == 2_000)
        if zero {
            try await store.zeroHeard(id: id, samples: 0..<8_000)
        } else {
            await store.close()
            store = fixture.store()
            try await store.open()
        }
        #expect(try await store.meeting(id: id)?.durationMs == 12_000)
        await store.close()
    }

    // MARK: Recovery

    @Test func aCutOffConversationKeepsItsSecondsAndIsNotAnnounced() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        try await heardPiece(store, id, samples: sineSamples(16_000))
        try await heardPiece(store, id, at: 4, samples: rampSamples(3 * 16_000), finish: false)
        await store.close()

        var reopened = fixture.store()
        try await reopened.open()
        #expect(await reopened.lastMeetingRecoveryBatch == nil)
        let record = try #require(try await reopened.meeting(id: id))
        #expect(record.state == .processing && record.origin == .heard && record.durationMs == 7_000)
        #expect(try await audio(reopened, id) == [pcm16(sineSamples(16_000)), pcm16(rampSamples(48_000))])

        // Beside a meeting that was cut off too, only the meeting is counted and named.
        let meeting = try await startMeeting(reopened, at: Date(timeIntervalSinceNow: -60))
        try await reopened.beginMeetingJournal(
            id: meeting, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await reopened.appendMeetingAudio(id: meeting, track: .me, samples: sineSamples(16_000))
        let later = try await reopened.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        try await heardPiece(reopened, later, samples: sineSamples(16_000), finish: false)
        await reopened.close()
        reopened = fixture.store()
        try await reopened.open()
        #expect(await reopened.lastMeetingRecoveryBatch == MeetingRecoveryBatch(count: 1, newestID: meeting))
        #expect(try await reopened.meeting(id: meeting)?.state == .interrupted)
        #expect(try await reopened.meeting(id: later)?.state == .processing)
        await reopened.close()
    }

    @Test func conversationsWaitApartFromMeetings() async throws {
        try await withStore { _, store in
            let start = try meetingDate("2026-12-01T09:00:00Z")
            let heard = try await finishedHeard(store, at: start)
            let laterHeard = try await finishedHeard(store, at: start.addingTimeInterval(10))
            let meeting = try await finishedMeeting(store, at: start.addingTimeInterval(20), state: .processing)
            #expect(try await store.meetingIDs(in: [.processing]) == [meeting])
            #expect(try await store.heardIDs(in: [.processing]) == [heard, laterHeard])
        }
    }

    // MARK: Delete

    @Test func trashUndoPutBackAndDeleteNowWorkAsForAMeeting() async throws {
        try await withStore { fixture, store in
            let id = try await finishedHeard(store, words: "huckleberry")
            let words = try await store.meetingSegments(id: id)
            let set = try await store.trashMeeting(id: id, at: Date())
            #expect(try await store.trashRows().map(\.id) == [id])
            _ = try await store.undoChangeSet(id: set, at: Date())
            #expect(try await store.trashRows().isEmpty)
            #expect(try await store.meetingSegments(id: id) == words)
            #expect(try await audio(store, id) == [pcm16(sineSamples(16_000))])
            try await store.trashMeeting(id: id, at: Date())
            _ = try await store.restoreMeeting(id: id, at: Date())
            #expect(try await store.meeting(id: id)?.trashedAt == nil)

            try await store.deleteMeetingNow(id: id)
            #expect(try await store.meeting(id: id) == nil)
            #expect(try await textHit(store, token: "huckleberry") == nil)
            #expect(recordingFiles(fixture).isEmpty)
        }
    }

    @Test func aConversationThatRecordsCannotBeTrashedOrErased() async throws {
        try await withStore { _, store in
            let id = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            try await heardPiece(store, id, samples: sineSamples(16_000), finish: false)
            await #expect(throws: StoreError.invalidJournal) { try await store.trashMeeting(id: id, at: Date()) }
            await #expect(throws: StoreError.invalidJournal) { try await store.deleteMeetingNow(id: id) }
            #expect(try await store.trashAllHeard(at: Date()).isEmpty)
            #expect(try await store.deleteAllHeardNow() == 0)
            #expect(try await store.discardHeard(id: id) == false)
            #expect(try await store.meeting(id: id)?.recordings.count == 1)
        }
    }

    @Test func onlyAConversationWithoutWordsIsDiscarded() async throws {
        try await withStore { fixture, store in
            let silent = try await finishedHeard(store)
            try await heardWords(store, silent, [])
            let spoken = try await finishedHeard(store, words: "mulberry")
            let meeting = try await finishedMeeting(store, at: Date())
            #expect(try await store.discardHeard(id: spoken) == false)
            #expect(try await store.discardHeard(id: meeting) == false)
            #expect(try await store.discardHeard(id: "gone") == false)
            #expect(try await store.discardHeard(id: silent))
            #expect(try await store.meeting(id: silent) == nil)
            #expect(try await store.trashRows().isEmpty)
            #expect(try await store.meeting(id: spoken)?.recordings.count == 1)
            #expect(recordingFiles(fixture).count == 3)
        }
    }

    @Test func audioNoPassHasReadIsNeverDiscarded() async throws {
        try await withStore { fixture, store in
            let waiting = try await finishedHeard(store)
            let failed = try await finishedHeard(store)
            try await store.markFinalFailed(id: failed, stoppedMs: 0)
            // A pass skips a piece whose finish could not move its file, and the next open brings the piece back.
            let skipped = try await finishedHeard(store)
            let piece = try #require(try await store.meeting(id: skipped)?.recordings.first?.id)
            try await unfinish(piece, fixture, store)
            try await heardWords(store, skipped, [])
            for (id, state) in [(waiting, MeetingState.processing), (failed, .failed), (skipped, .done)] {
                #expect(try await store.meeting(id: id)?.state == state)
                #expect(try await store.discardHeard(id: id) == false)
                #expect(try await store.meeting(id: id)?.recordings.count == 1)
            }
            #expect(recordingFiles(fixture).count == 3)

            // The library failed before the first second: nothing to read, so no pass has to come first.
            let empty = try await store.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
            try await store.finishHeard(id: empty, endedAt: Date())
            #expect(try await store.discardHeard(id: empty))
            #expect(try await store.meeting(id: empty) == nil)
        }
    }

    /// Trash's Delete Now is `deleteTrashedItem`, not `deleteMeetingNow`.
    @Test func deleteNowFromTrashTakesTheFileAndTheKeyAtOnce() async throws {
        try await withStore { fixture, store in
            let id = try await finishedHeard(store, words: "lingonberry")
            let key = try #require(
                try await store.withDatabase { try Data.fetchOne($0, sql: "SELECT wrapped_file_key FROM recording") })
            try await store.trashMeeting(id: id, at: Date())
            #expect(contains(key, in: try await decryptedPages(store)))
            #expect(try await store.deleteTrashedItem(id: id, kind: .heard))
            #expect(recordingFiles(fixture).isEmpty)
            let pages = try await decryptedPages(store)
            #expect(!contains(key, in: pages) && !contains(Data("lingonberry".utf8), in: pages))
        }
    }

    /// A page that plays a conversation is stopped while its audio is still what the page reads.
    @Test func playbackStopsBeforeAnythingChanges() async throws {
        try await withStore { _, store in
            let database = try #require(await store.pool)
            @Sendable func rows() -> [String] {
                let sql = """
                    SELECT m.id || ' ' || ifnull(m.trashed_at, 'kept') || ' ' || r.id FROM meeting m
                    JOIN recording r ON r.subject_id = m.id
                    """
                return (try? database.read { try String.fetchAll($0, sql: sql) }) ?? []
            }
            let calls = Mutex<[(ids: Set<String>?, rows: [String])]>([])
            await store.setMeetingPlaybackInvalidationHandler { ids in
                let now = rows()
                calls.withLock { $0.append((ids, now)) }
            }
            func check(trashed: Bool = false, _ change: (String) async throws -> Void) async throws {
                let id = try await finishedHeard(store)
                try await heardWords(store, id, [])
                if trashed { try await store.trashMeeting(id: id, at: Date()) }
                let before = rows()
                calls.withLock { $0 = [] }
                try await change(id)
                let made = calls.withLock { $0 }
                #expect(made.map(\.ids) == [[id]])
                #expect(made.map(\.rows) == [before] && before.count == 1 && rows() != before)
                _ = try await store.deleteAllHeardNow()
            }
            try await check { try await store.zeroHeard(id: $0, samples: 0..<100) }
            try await check { _ in _ = try await store.trashAllHeard(at: Date()) }
            try await check { _ in _ = try await store.deleteAllHeardNow() }
            try await check { _ = try await store.discardHeard(id: $0) }
            try await check(trashed: true) { _ = try await store.deleteTrashedItem(id: $0, kind: .heard) }
            await store.setMeetingPlaybackInvalidationHandler(nil)
        }
    }

    @Test func deleteAllTakesEveryConversationAndNoMeeting() async throws {
        try await withStore { fixture, store in
            let first = try await finishedHeard(store, words: "boysenberry")
            let second = try await finishedHeard(store)
            let meeting = try await finishedMeeting(store, at: Date())
            let kept = try #require(try await store.meeting(id: meeting))
            #expect(try await store.hasHeard())
            #expect(
                try await store.heardBytes() == 2
                    * (AudioFile.headerLength + AudioFile.frameLength(samples: 16_000, format: .int16)))

            let sets = try await store.trashAllHeard(at: Date())
            #expect(sets.count == 2)
            #expect(try await store.hasHeard() == false)
            #expect(Set(try await store.trashRows().map(\.id)) == [first, second])
            for set in sets { _ = try await store.undoChangeSet(id: set, at: Date()) }
            #expect(try await store.hasHeard())
            #expect(try await store.trashRows().isEmpty)

            try await store.trashMeeting(id: first, at: Date())
            #expect(try await store.deleteAllHeardNow() == 2)
            for id in [first, second] { #expect(try await store.meeting(id: id) == nil) }
            #expect(try await store.heardBytes() == 0)
            #expect(try await store.meeting(id: meeting) == kept)
            #expect(recordingFiles(fixture) == kept.recordings.map { "\($0.id).haloaudio" }.sorted())
        }
    }
}

extension LocalStore {
    fileprivate func setHeardZeroStep(_ step: (@Sendable (HeardZeroStep) throws -> Void)?) { afterHeardZeroStep = step }

    /// The next frame lands halfway and throws what `FileHandle` throws on a full disk; later ones land.
    fileprivate func failNextFrameHalfway() {
        let failed = Mutex(false)
        journalFrameWriter = { handle, data in
            guard
                failed.withLock({ failed in
                    defer { failed = true }
                    return !failed
                })
            else {
                return try handle.write(contentsOf: data)
            }
            try handle.write(contentsOf: data.prefix(data.count / 2))
            throw NSError(
                domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        }
    }
}
