import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct RetentionTests {
    @Test func dictationExpiresAtThirtyDays() async throws {
        let removed = try await retained(created: "2026-01-01T00:00:00Z", at: "2026-01-31T00:00:00Z")
        #expect(removed.text == nil)
        #expect(removed.recordings == 0)
        #expect(removed.audioExists == false)
        #expect(removed.fts == 0)
        let kept = try await retained(created: "2026-01-01T00:00:00Z", at: "2026-01-30T23:59:59Z")
        #expect(kept.text == "expire-me")
        #expect(kept.recordings == 1)
        #expect(kept.audioExists == true)
        #expect(kept.fts == 1)
    }

    @Test func meetingAudioExpiresAndTheTextStays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        let meeting = try await store.insertMeeting(title: "stand up", createdAt: created)
        let recording = try await store.writeRecording(
            subject: .meeting, subjectID: meeting, samples: [0.5], createdAt: created)
        let instant = try #require(StoreTime.date(from: "2026-01-31T00:00:00Z"))
        try await store.runRetention(at: instant)
        #expect(try await store.meetingTitle(id: meeting) == "stand up")
        #expect(try await store.search(.meeting, query: "stand") == [meeting])
        #expect(try await store.recordingCount(subject: .meeting, subjectID: meeting) == 0)
        #expect(
            !FileManager.default.fileExists(atPath: fixture.root.appending(path: "Audio/\(recording).haloaudio").path))
    }

    @Test func aNoteIsKept() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try #require(StoreTime.date(from: "2025-01-01T00:00:00Z"))
        let note = try await store.insertNote(title: "old", body: "still here", createdAt: created)
        let instant = try #require(StoreTime.date(from: "2026-06-01T00:00:00Z"))
        try await store.runRetention(at: instant)
        #expect(try await store.noteBody(id: note) == "still here")
    }

    @Test func aDeletedFolderNameExpiresAtThirtyDays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let deleted = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        let created = try await store.createFolder(name: "FirstFolderToken", parentID: nil, at: deleted)
        let folder = try #require(try await store.folders().first).id
        let renamed = try await store.renameFolder(id: folder, name: "SecondFolderToken", at: deleted)
        let deletion = try await store.deleteFolder(id: folder, at: deleted)

        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-30T23:59:59Z")))
        #expect(try await undoState(store, id: deletion) == "available")
        #expect(try await storedValues(store, objectID: folder).contains("SecondFolderToken"))

        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-31T00:00:00Z")))
        for set in [created, renamed, deletion] {
            #expect(try await undoState(store, id: set) == "expired")
        }
        #expect(try await storedValues(store, objectID: folder).isEmpty)
        let undo = try await store.undoChangeSet(
            id: deletion, at: try #require(StoreTime.date(from: "2026-01-31T00:00:01Z")))
        #expect(undo.state == .expired)
        #expect(try await store.folders().isEmpty)
    }

    @Test func aDeletedTagPathExpiresAtThirtyDays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let deleted = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        let note = try await store.insertNote(title: nil, body: "b", createdAt: deleted)
        try await store.tagNotes(ids: [note], path: "tagtoken", at: deleted)
        let tag = try #require(try await store.tags().first).id
        let deletion = try await store.deleteTag(id: tag, at: deleted)
        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-31T00:00:00Z")))
        #expect(try await undoState(store, id: deletion) == "expired")
        #expect(try await storedValues(store, objectID: tag).isEmpty)
    }

    @Test func aFolderBroughtBackKeepsItsName() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let deleted = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        try await store.createFolder(name: "Kept", parentID: nil, at: deleted)
        let folder = try #require(try await store.folders().first).id
        let deletion = try await store.deleteFolder(id: folder, at: deleted)
        _ = try await store.undoChangeSet(id: deletion, at: deleted)
        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-03-01T00:00:00Z")))
        #expect(try await storedValues(store, objectID: folder).contains("Kept"))
        #expect(try await store.folders().map(\.name) == ["Kept"])
    }

    // MARK: Dictation history windows (add-dictation-history D5)

    private static let day: TimeInterval = 86_400
    private static let created = Date(timeIntervalSince1970: 1_767_225_600)  // 2026-01-01T00:00:00Z

    @Test func defaultWindowDeletesAtDayThirty() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await doneDictation(store, at: Self.created)
        let audio = try await audioURL(fixture, store, id)
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: 30 * Self.day, untilTranscribed: false,
            at: Self.created.addingTimeInterval(30 * Self.day - 1))
        #expect(try await store.dictation(id: id)?.hasAudio == true)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: 30 * Self.day, untilTranscribed: false,
            at: Self.created.addingTimeInterval(30 * Self.day))
        #expect(try await store.dictation(id: id) == nil)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func shortAudioWindowKeepsTheText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await doneDictation(store, at: Self.created)
        let audio = try await audioURL(fixture, store, id)
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: Self.day, untilTranscribed: false,
            at: Self.created.addingTimeInterval(2 * Self.day))
        let record = try #require(try await store.dictation(id: id))
        #expect(record.rawText == "keep the words")
        #expect(!record.hasAudio)
        #expect(record.recordingID == nil)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(try await store.search(.dictation, query: "words") == [id])
    }

    @Test func untilTranscribedKeepsUntranscribedAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let done = try await doneDictation(store, at: Self.created)
        let doneAudio = try await audioURL(fixture, store, done)
        let waiting = try await untranscribedDictation(store, at: Self.created)
        let waitingAudio = try await audioURL(fixture, store, waiting)
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: 0, untilTranscribed: true,
            at: Self.created.addingTimeInterval(60))
        let doneRecord = try #require(try await store.dictation(id: done))
        #expect(doneRecord.rawText == "keep the words")
        #expect(!doneRecord.hasAudio)
        #expect(!FileManager.default.fileExists(atPath: doneAudio.path))
        let waitingRecord = try #require(try await store.dictation(id: waiting))
        #expect(waitingRecord.state == .untranscribed)
        #expect(waitingRecord.hasAudio)
        #expect(FileManager.default.fileExists(atPath: waitingAudio.path))
        // A later sweep with an audio window still leaves untranscribed audio with its dictation.
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: Self.day, untilTranscribed: false,
            at: Self.created.addingTimeInterval(10 * Self.day))
        #expect(try await store.dictation(id: waiting)?.hasAudio == true)
    }

    @Test func foreverNeverDeletes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await doneDictation(store, at: Self.created)
        let year2100 = try #require(StoreTime.date(from: "2100-01-01T00:00:00Z"))
        try await store.applyDictationRetention(
            keepSeconds: nil, audioSeconds: nil, untilTranscribed: false, at: year2100)
        try await store.runRetention(at: year2100)
        let record = try #require(try await store.dictation(id: id))
        #expect(record.hasAudio)
        #expect(record.expiresAt == StoreTime.date(from: StoreTime.forever))
        #expect(record.audioExpiresAt == nil)
    }

    @Test func aRecordingDictationIsNeverSwept() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let session = UUID()
        try await store.beginDictationJournal(
            id: session, createdAt: Self.created, language: "en", mode: "handsFree", appName: nil, bundleID: nil,
            expiresAt: Self.created.addingTimeInterval(Self.day), audioExpiresAt: Self.created)
        let samples = sineSamples(20_000)
        try await appendInChunks(store, id: session, samples: samples)
        let later = Self.created.addingTimeInterval(400 * Self.day)
        try await store.applyDictationRetention(
            keepSeconds: Self.day, audioSeconds: 0, untilTranscribed: true, at: later)
        try await store.runRetention(at: later)
        let open = try #require(try await store.dictation(id: LocalStore.key(session)))
        #expect(open.state == .recording)
        let recordingID = try #require(open.recordingID)
        let staging = fixture.root.appending(path: "Staging/\(recordingID).haloaudio")
        #expect(FileManager.default.fileExists(atPath: staging.path))
        try await store.finishDictationJournal(id: session, text: textFields("still here"))
        #expect(try await store.readSamples(recordingID: recordingID) == samples)
    }

    @Test func shorteningRemovesExactlyThePredictedItems() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Self.created.addingTimeInterval(60 * Self.day)
        var ages: [String: Double] = [:]
        for age in [0.5, 1, 3, 6.9, 8, 10, 20, 29] {
            ages[try await doneDictation(store, at: now.addingTimeInterval(-age * Self.day))] = age
        }
        let waiting = try await untranscribedDictation(store, at: now.addingTimeInterval(-2 * Self.day))
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: 30 * Self.day, untilTranscribed: false, at: now)
        #expect(try await store.dictationSummaries(before: nil, limit: 50).count == 9)

        let predicted = try await store.dictationCount(createdBefore: now.addingTimeInterval(-7 * Self.day))
        #expect(predicted == 4)
        try await store.applyDictationRetention(
            keepSeconds: 7 * Self.day, audioSeconds: 7 * Self.day, untilTranscribed: false, at: now)
        let left = Set(try await store.dictationSummaries(before: nil, limit: 50).map(\.id))
        #expect(left.count == 9 - predicted)
        #expect(left == Set(ages.filter { $0.value < 7 }.keys).union([waiting]))

        let audioBefore = regularFiles(under: fixture.root.appending(path: "Audio")).count
        let predictedAudio = try await store.dictationAudioCount(createdBefore: now.addingTimeInterval(-Self.day))
        #expect(predictedAudio == 3)
        try await store.applyDictationRetention(
            keepSeconds: 7 * Self.day, audioSeconds: Self.day, untilTranscribed: false, at: now)
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).count == audioBefore - predictedAudio)
        for (id, age) in ages where age < 7 {
            #expect(try await store.dictation(id: id)?.hasAudio == (age < 1), "age \(age)")
        }
        #expect(try await store.dictation(id: waiting)?.hasAudio == true)
    }

    // MARK: Meeting audio (add-meeting-capture D6)

    /// Spec "Thirty days": both recordings go, the meeting and its final segments stay.
    @Test func meetingAudioGoesAfterThirtyDays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Self.created, title: "Retro", state: .processing)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Ship it")],
            engine: "parakeetUltra", ms: 100)
        try await store.setMeetingState(id: id, .done)
        try await store.applyMeetingRetention(
            audioSeconds: 30 * Self.day, untilTranscribed: false, at: Self.created.addingTimeInterval(29 * Self.day))
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)

        try await store.applyMeetingRetention(
            audioSeconds: 30 * Self.day, untilTranscribed: false, at: Self.created.addingTimeInterval(31 * Self.day))
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 0)
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        let record = try #require(try await store.meeting(id: id))
        #expect(record.title == "Retro")
        #expect(!record.hasAudio)
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["Ship it"])
        #expect(try await store.search(.meeting, query: "ship") == [id])
    }

    /// Spec "Default windows": the call's audio (7 days) goes before my side's (30 days); each track's window is
    /// applied to its own recordings only.
    @Test func eachTrackKeepsItsOwnWindow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Self.created, title: "Call", state: .done)
        let at = Self.created.addingTimeInterval(8 * Self.day)
        try await store.applyMeetingRetention(track: .me, audioSeconds: 30 * Self.day, untilTranscribed: false, at: at)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)
        #expect(try await store.meetingAudioCount(track: .others, createdBefore: Self.created) == 1)
        try await store.applyMeetingRetention(
            track: .others, audioSeconds: 7 * Self.day, untilTranscribed: false, at: at)
        let record = try #require(try await store.meeting(id: id))
        #expect(record.recordings.map(\.track) == [.me])
        #expect(try await store.meetingAudioCount(track: .others, createdBefore: nil) == 0)
        #expect(try await store.meetingAudioCount(track: .me, createdBefore: nil) == 1)
    }

    /// Spec "Not yet transcribed": an `interrupted` meeting keeps its audio past the window, and so does a
    /// `processing` one. A `failed` one keeps it only through its grace (#193, `MeetingAudioWindowTests`).
    @Test func meetingAudioWaitsForTheFinalPass() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        var ids: [String] = []
        for state in [MeetingState.interrupted, .processing] {
            ids.append(try await finishedMeeting(store, at: Self.created, state: state))
        }
        try await store.applyMeetingRetention(
            audioSeconds: 30 * Self.day, untilTranscribed: false, at: Self.created.addingTimeInterval(60 * Self.day))
        for id in ids {
            #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)
        }
    }

    @Test func meetingAudioKeptForever() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Self.created)
        try await store.applyMeetingRetention(
            audioSeconds: nil, untilTranscribed: false, at: Self.created.addingTimeInterval(400 * Self.day))
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)
        try await store.runRetention(at: Self.created.addingTimeInterval(4_000 * Self.day))
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)
    }

    @Test func meetingAudioUntilTranscribedGoesWithTheFinalPass() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date(), state: .processing)
        try await store.applyMeetingRetention(audioSeconds: 30 * Self.day, untilTranscribed: true, at: Date())
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)
        // A journal begun under Until transcribed expires at its start and waits for the final pass too.
        let next = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: next, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: Date())
        try await store.appendMeetingAudio(id: next, track: .me, samples: sineSamples(16_000))
        try await store.runRetention(at: Date().addingTimeInterval(1))
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).count == 1)

        try await store.setMeetingState(id: id, .done)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 0)
        #expect(try await store.meeting(id: id)?.state == .done)
        #expect(regularFiles(under: fixture.root.appending(path: "Staging")).count == 1)
    }
}

private func doneDictation(_ store: LocalStore, at date: Date) async throws -> String {
    let id = UUID()
    try await beginJournal(store, id: id, at: date)
    try await appendInChunks(store, id: id, samples: sineSamples(4_000))
    try await store.finishDictationJournal(id: id, text: textFields("keep the words"))
    return LocalStore.key(id)
}

private func untranscribedDictation(_ store: LocalStore, at date: Date) async throws -> String {
    let id = UUID()
    try await beginJournal(store, id: id, at: date)
    try await appendInChunks(store, id: id, samples: sineSamples(4_000))
    try await store.markUntranscribed(id: id)
    return LocalStore.key(id)
}

private func audioURL(_ fixture: StoreFixture, _ store: LocalStore, _ id: String) async throws -> URL {
    let recordingID = try #require(try await store.dictation(id: id)?.recordingID)
    let url = fixture.root.appending(path: "Audio/\(recordingID).haloaudio")
    #expect(FileManager.default.fileExists(atPath: url.path))
    return url
}

private func undoState(_ store: LocalStore, id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [id])
    }
}

/// Every non-null before or after value the journal holds for one object.
private func storedValues(_ store: LocalStore, objectID: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: """
                SELECT before_value FROM change_field WHERE object_id = ? AND before_value IS NOT NULL
                UNION ALL
                SELECT after_value FROM change_field WHERE object_id = ? AND after_value IS NOT NULL
                """,
            arguments: [objectID, objectID])
    }
}

private struct Retained {
    var text: String?
    var recordings: Int
    var audioExists: Bool
    var fts: Int
}

private func retained(created: String, at instant: String) async throws -> Retained {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    let createdAt = try #require(StoreTime.date(from: created))
    let id = try await store.insertDictation(
        rawText: "expire-me", cleanedText: nil, bundleID: nil, createdAt: createdAt)
    let recording = try await store.writeRecording(
        subject: .dictation, subjectID: id, samples: [0.1], createdAt: createdAt)
    let when = try #require(StoreTime.date(from: instant))
    try await store.runRetention(at: when)
    let fts = try await store.withDatabase { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM dictation_fts WHERE dictation_fts MATCH ?",
            arguments: ["expire"]
        ) ?? 0
    }
    let audio = fixture.root.appending(path: "Audio/\(recording).haloaudio")
    return Retained(
        text: try await store.dictationRawText(id: id),
        recordings: try await store.recordingCount(subject: .dictation, subjectID: id),
        audioExists: FileManager.default.fileExists(atPath: audio.path),
        fts: fts
    )
}
