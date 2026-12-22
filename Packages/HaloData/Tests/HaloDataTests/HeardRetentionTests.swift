import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// The two limits of what Always-on heard (add-always-on D9), on the store's clock.
@Suite struct HeardRetentionTests {
    /// In the future, so nothing but the test's own clock reaches a limit: a finished pass sweeps at the real time.
    private let start = Date(timeIntervalSince1970: 4_102_477_200)  // 2100-01-01 09:00 UTC
    private let past = Date(timeIntervalSince1970: 1_772_355_600)  // 2026-03-01 09:00 UTC
    private let day: TimeInterval = 86_400

    private func withStore(_ body: (StoreFixture, LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(fixture, store)
        await store.close()
    }

    private func recordings(_ store: LocalStore, _ id: String) async throws -> Int {
        try await store.recordingCount(subject: .meeting, subjectID: id)
    }

    private func audioFiles(_ fixture: StoreFixture) -> Int {
        ["Audio", "Staging"].flatMap { regularFiles(under: fixture.root.appending(path: $0)) }.count
    }

    @Test func theWordsGoAtTheirLimitAndNotASecondSooner() async throws {
        try await withStore { fixture, store in
            let limit = start.addingTimeInterval(30 * day)
            let id = try await finishedHeard(store, at: start, words: "tamarillo", textExpiresAt: limit)
            let forever = try await finishedHeard(store, at: start, words: "feijoa")
            try await store.runRetention(at: limit.addingTimeInterval(-1))
            #expect(try await store.meeting(id: id) != nil)
            try await store.runRetention(at: limit)
            #expect(try await store.meeting(id: id) == nil)
            #expect(try await textHit(store, token: "tamarillo") == nil)
            #expect(audioFiles(fixture) == 1)
            // Forever means forever, whatever the clock says.
            try await store.runRetention(at: start.addingTimeInterval(4_000 * day))
            #expect(try await store.meetingSegments(id: forever).map(\.text) == ["feijoa"])
        }
    }

    @Test func theAudioGoesAtItsLimitAndTheWordsStay() async throws {
        try await withStore { fixture, store in
            let limit = start.addingTimeInterval(day)
            let id = try await finishedHeard(store, at: start, words: "salak", audioExpiresAt: limit)
            let recording = try #require(try await store.meeting(id: id)?.recordings.first?.id)
            let key = try #require(try await wrappedKey(store, recordingID: recording))
            try await store.runRetention(at: limit.addingTimeInterval(-1))
            #expect(try await recordings(store, id) == 1)
            try await store.runRetention(at: limit)
            #expect(try await recordings(store, id) == 0)
            #expect(audioFiles(fixture) == 0)
            #expect(!contains(key, in: try await decryptedPages(store)))
            #expect(try await store.meetingSegments(id: id).map(\.text) == ["salak"])
        }
    }

    /// A hard limit: the transcript that never came does not keep the audio, as it does for a meeting. With nothing left
    /// to read the conversation goes too, unless a piece is still inside its limit.
    @Test(arguments: [MeetingState.processing, .failed, .interrupted])
    func audioWithoutATranscriptGoesOnTimeAndTakesTheConversation(state: MeetingState) async throws {
        try await withStore { fixture, store in
            let limit = start.addingTimeInterval(day)
            let id = try await finishedHeard(store, at: start, audioExpiresAt: limit)
            let two = try await store.createHeard(startedAt: start, language: "en", textExpiresAt: nil)
            try await heardPiece(store, two, samples: sineSamples(16_000), createdAt: start, audioExpiresAt: limit)
            try await heardPiece(
                store, two, at: 60, samples: rampSamples(16_000), createdAt: start,
                audioExpiresAt: limit.addingTimeInterval(60))
            try await store.finishHeard(id: two, endedAt: start.addingTimeInterval(61))
            let meeting = try await finishedMeeting(store, at: start, state: .processing, audioExpiresAt: limit)
            for each in [id, two] where state != .processing { try await store.setMeetingState(id: each, state) }

            try await store.runRetention(at: limit.addingTimeInterval(-1))
            #expect(try await recordings(store, id) == 1)
            try await store.runRetention(at: limit)
            #expect(try await store.meeting(id: id) == nil)
            #expect(try await store.meeting(id: two)?.recordings.map(\.startOffsetMs) == [60_000])
            #expect(try await recordings(store, meeting) == 2, "a waiting meeting keeps its own rule")
            try await store.runRetention(at: limit.addingTimeInterval(60))
            #expect(try await store.meeting(id: two) == nil)
            #expect(audioFiles(fixture) == 2)
        }
    }

    @Test func bothLimitsGoOnInTrash() async throws {
        try await withStore { _, store in
            let audioLimit = start.addingTimeInterval(day)
            let textLimit = start.addingTimeInterval(20 * day)
            let id = try await finishedHeard(
                store, at: start, words: "cherimoya", textExpiresAt: textLimit, audioExpiresAt: audioLimit)
            let waiting = try await finishedHeard(
                store, at: start, textExpiresAt: textLimit, audioExpiresAt: audioLimit)
            // Trashed late, so its 30 days in Trash end after both limits.
            for each in [id, waiting] { try await store.trashMeeting(id: each, at: start.addingTimeInterval(3_600)) }
            try await store.runRetention(at: audioLimit)
            #expect(try await store.meeting(id: waiting) == nil)
            #expect(try await store.meeting(id: id)?.recordings.isEmpty == true)
            try await store.runRetention(at: textLimit.addingTimeInterval(-1))
            #expect(try await store.trashRows().map(\.eraseAt) == [textLimit])
            try await store.runRetention(at: textLimit)
            #expect(try await store.meeting(id: id) == nil)

            // Trash's own 30 days still end first for one whose words are kept longer.
            let old = try await finishedHeard(store, at: start, words: "jabuticaba")
            try await store.trashMeeting(id: old, at: start)
            try await store.runRetention(at: start.addingTimeInterval(30 * day))
            #expect(try await store.meeting(id: old) == nil)
        }
    }

    @Test func aConversationThatRecordsAndAPieceNotYetSalvagedAreSkipped() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let limit = past.addingTimeInterval(3_600)
        let recording = try await store.createHeard(startedAt: past, language: "en", textExpiresAt: limit)
        try await heardPiece(store, recording, samples: sineSamples(16_000), createdAt: past, audioExpiresAt: limit)
        try await heardPiece(
            store, recording, at: 5, samples: rampSamples(16_000), createdAt: past, audioExpiresAt: limit, finish: false
        )
        // Its finish moved nothing: the file is still in `Staging/` and the row has no frame count.
        let stuck = try await finishedHeard(store, at: past, audioExpiresAt: limit)
        let piece = try #require(try await store.meeting(id: stuck)?.recordings.first?.id)
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: "Audio/\(piece).haloaudio"),
            to: fixture.root.appending(path: "Staging/\(piece).haloaudio"))
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE recording SET frame_count = 0, relative_path = ? WHERE id = ?",
                arguments: ["Staging/\(piece).haloaudio", piece])
        }

        try await store.runRetention(at: limit.addingTimeInterval(day))
        #expect(try await recordings(store, recording) == 2)
        #expect(try await recordings(store, stuck) == 1)
        try await store.appendMeetingAudio(id: recording, track: .me, samples: sineSamples(16_000))
        await store.close()

        // The next open salvages both, and then the limits hold at once.
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meeting(id: recording) == nil)
        #expect(try await reopened.meeting(id: stuck) == nil)
        #expect(audioFiles(fixture) == 0)
        await reopened.close()
    }

    /// A meeting's unreadable track is kept as evidence. A conversation's is past a limit that promises a time.
    @Test func anUnreadablePieceGoesAtTheOpenAfterItsLimit() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let expired = try await store.createHeard(startedAt: start, language: "en", textExpiresAt: nil)
        try await heardPiece(
            store, expired, samples: sineSamples(16_000), audioExpiresAt: Date(timeIntervalSinceNow: -60), finish: false
        )
        let current = try await store.createHeard(startedAt: start, language: "en", textExpiresAt: nil)
        try await heardPiece(
            store, current, samples: sineSamples(16_000), audioExpiresAt: Date(timeIntervalSinceNow: day), finish: false
        )
        await store.close()
        for file in regularFiles(under: fixture.root.appending(path: "Staging")) {
            try flipByte(file, at: AudioFile.headerLength + 20)
        }

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meeting(id: expired) == nil)
        #expect(try await reopened.meeting(id: current)?.recordings.map(\.frameCount) == [0])
        try await reopened.runRetention(at: Date())
        #expect(audioFiles(fixture) == 1)
        await reopened.close()
    }

    @Test func aPageThatPlaysAnExpiringConversationIsStoppedFirst() async throws {
        try await withStore { _, store in
            let limit = start.addingTimeInterval(day)
            let audio = try await finishedHeard(store, at: start, words: "rambutan", audioExpiresAt: limit)
            let words = try await finishedHeard(store, at: start, words: "langsat", textExpiresAt: limit)
            let kept = try await finishedHeard(store, at: start, words: "longan")
            let calls = Mutex<[Set<String>?]>([])
            let stillThere = Mutex<[Bool]>([])
            let database = try #require(await store.pool)
            await store.setMeetingPlaybackInvalidationHandler { ids in
                calls.withLock { $0.append(ids) }
                let count = try? database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM recording") }
                stillThere.withLock { $0.append(count == 3) }
            }
            try await store.runRetention(at: limit.addingTimeInterval(-1))
            #expect(calls.withLock { $0 }.isEmpty)
            try await store.runRetention(at: limit)
            #expect(calls.withLock { $0 } == [[audio, words]])
            #expect(stillThere.withLock { $0 } == [true])
            #expect(try await store.meeting(id: kept)?.recordings.count == 1)
            await store.setMeetingPlaybackInvalidationHandler(nil)
        }
    }

    @Test func aNewChoiceRecountsBothLimitsAndSaysWhatItErased() async throws {
        try await withStore { _, store in
            let now = start.addingTimeInterval(40 * day)
            let old = try await finishedHeard(
                store, at: start, words: "ackee", textExpiresAt: start.addingTimeInterval(90 * day))
            let recent = try await finishedHeard(store, at: now.addingTimeInterval(-2 * day), words: "bignay")
            let today = try await finishedHeard(store, at: now.addingTimeInterval(-60), words: "calamansi")
            let meeting = try await finishedMeeting(
                store, at: start, audioExpiresAt: now.addingTimeInterval(day))
            let kept = try #require(try await store.meeting(id: meeting))

            #expect(try await store.heardCount(textBefore: now.addingTimeInterval(-30 * day), audioBefore: nil) == 1)
            #expect(try await store.heardCount(textBefore: nil, audioBefore: now.addingTimeInterval(-day)) == 2)
            #expect(try await store.heardCount(textBefore: nil, audioBefore: nil) == 0)
            #expect(
                try await store.heardCount(
                    textBefore: now.addingTimeInterval(-30 * day), audioBefore: now.addingTimeInterval(-day)) == 2)

            var erased = try await store.applyHeardRetention(textSeconds: 30 * day, audioSeconds: day, at: now)
            #expect(erased == HeardRetention(conversations: 1, audio: 1))
            #expect(try await store.meeting(id: old) == nil)
            #expect(try await store.meeting(id: recent)?.recordings.isEmpty == true)
            let record = try #require(try await store.meeting(id: today))
            #expect(record.heardExpiresAt == record.createdAt.addingTimeInterval(30 * day))
            #expect(record.recordings.map(\.audioExpiresAt) == [record.createdAt.addingTimeInterval(day)])
            #expect(try await store.meeting(id: meeting) == kept, "a meeting has its own setting")

            erased = try await store.applyHeardRetention(textSeconds: nil, audioSeconds: 7 * day, at: now)
            #expect(erased == HeardRetention())
            #expect(try await store.meeting(id: today)?.heardExpiresAt == nil)
            #expect(
                try await store.heardCount(textBefore: nil, audioBefore: now) == 1, "words alone have no audio to lose")
        }
    }

    /// Keep my meeting audio, Delete All Meeting Audio and their counts belong to meetings.
    @Test func theMeetingAudioSettingsLeaveConversationsAlone() async throws {
        try await withStore { _, store in
            let limit = start.addingTimeInterval(day)
            let id = try await finishedHeard(store, at: start, words: "dabai", audioExpiresAt: limit)
            let meeting = try await finishedMeeting(store, at: start)
            let kept = try #require(try await store.meeting(id: id))
            #expect(LocalStore.failedMeetingAudioDeletion(kept) == nil)
            #expect(try await store.meetingAudioCount(createdBefore: nil) == 1)
            try await store.applyMeetingRetention(audioSeconds: nil, untilTranscribed: false, at: start)
            try await store.applyMeetingRetention(track: .me, audioSeconds: 7 * day, untilTranscribed: false, at: start)
            #expect(try await store.meeting(id: id) == kept)
            try await store.applyMeetingRetention(audioSeconds: nil, untilTranscribed: true, at: start)
            #expect(try await recordings(store, meeting) == 0)
            #expect(try await store.meeting(id: id) == kept)
            let second = try await finishedMeeting(store, at: start)
            try await store.deleteAllMeetingAudio()
            #expect(try await recordings(store, second) == 0)
            #expect(try await store.meeting(id: id) == kept)
        }
    }

    /// A final pass that ends after the audio limit writes the words and lets the audio go in the same call.
    @Test func aLatePassKeepsItsWordsAndDropsTheAudio() async throws {
        try await withStore { _, store in
            let id = try await finishedHeard(store, at: past, audioExpiresAt: past.addingTimeInterval(day))
            try await heardWords(store, id, [(0, 900, "marang")])
            #expect(try await store.meetingSegments(id: id).map(\.text) == ["marang"])
            #expect(try await recordings(store, id) == 0)
        }
    }
}
