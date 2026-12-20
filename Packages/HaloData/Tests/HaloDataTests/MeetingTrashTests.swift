import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingTrashTests {
    private func pending(_ store: LocalStore) async throws -> [String] {
        try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT relative_path FROM meeting_purge_pending ORDER BY relative_path")
        }
    }

    /// Stop at the real transaction boundary, before the caller can checkpoint or unlink.
    @Test(arguments: [false, true])
    func interruptedPurgeDrainsBeforeRecovery(withAudio: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let kept = try await finishedMeeting(store, at: Date())
        let other = try #require(try await store.meeting(id: kept)?.recordings.first)
        let untouched = fixture.root.appending(path: "Audio/\(other.id).haloaudio")
        let original = try Data(contentsOf: untouched)
        let id: String
        if withAudio {
            id = try await finishedMeeting(store, at: Date())
        } else {
            id = try await startMeeting(store)
            try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 0)
        }
        let record = try #require(try await store.meeting(id: id))
        let audioPaths = record.recordings.map { "Audio/\($0.id).haloaudio" }.sorted()
        let stagedPaths = record.recordings.map { "Staging/\($0.id).haloaudio" }.sorted()
        #expect(audioPaths.count == (withAudio ? 2 : 0))
        let handlers = await store.derivedHandlers
        try await store.withWrite { db in
            // The file move landed, but the recording still points at its old staging path.
            for (finished, staging) in zip(audioPaths, stagedPaths) {
                try db.execute(
                    sql: "UPDATE recording SET relative_path = ? WHERE relative_path = ?",
                    arguments: [staging, finished])
            }
            try LocalStore.purgeInactiveMeeting(db, id: id, handlers: handlers)
        }
        #expect(try await pending(store) == [""] + audioPaths + stagedPaths)
        #expect(try await store.meeting(id: id) == nil)
        if let first = audioPaths.first {
            try FileManager.default.removeItem(at: fixture.root.appending(path: first))
        }
        await store.close()
        for _ in 0..<2 {
            let reopened = fixture.store()
            try await reopened.open()
            #expect(try await pending(reopened).isEmpty)
            #expect(try await reopened.meeting(id: id) == nil)
            #expect(try Data(contentsOf: untouched) == original)
            for path in audioPaths + stagedPaths {
                #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: path).path))
            }
            await reopened.close()
        }
    }

    @Test func failedUnlinkKeepsReceiptAndNeverRestoresDeletedRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        let track = try #require(try await store.meeting(id: id)?.recordings.first)
        let path = "Audio/\(track.id).haloaudio"
        let file = fixture.root.appending(path: path)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        await #expect(throws: StoreError.fileSystem) {
            try await store.deleteMeetingNow(id: id)
        }
        #expect(try await store.meeting(id: id) == nil)
        #expect(try await pending(store).contains(path))
        await store.close()
        // The receipt waits for the next open. It never keeps the library closed.
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await pending(reopened).contains(path))
        #expect(try await reopened.meeting(id: id) == nil)
        await reopened.close()
        try? FileManager.default.removeItem(at: file)
        let last = fixture.store()
        try await last.open()
        #expect(try await pending(last).isEmpty)
        #expect(try await last.meeting(id: id) == nil)
        await last.close()
    }

    @Test func purgePreservesFilesOutsideTheLibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        let track = try #require(try await store.meeting(id: id)?.recordings.first)
        let name = "\(track.id).haloaudio"
        let manager = FileManager.default
        let audio = fixture.root.appending(path: "Audio")
        let parked = fixture.root.appending(path: "Audio-parked")
        let outside = fixture.support.appending(path: "unrelated-audio")
        try manager.createDirectory(at: outside, withIntermediateDirectories: false)
        let sentinel = outside.appending(path: name)
        let original = Data("unrelated".utf8)
        try original.write(to: sentinel)
        try manager.moveItem(at: audio, to: parked)
        try manager.createSymbolicLink(at: audio, withDestinationURL: outside)

        await #expect(throws: StoreError.fileSystem) { try await store.deleteMeetingNow(id: id) }
        #expect(try Data(contentsOf: sentinel) == original)
        #expect(try await pending(store).contains("Audio/\(name)"))
        await store.close()
        // Opening with the link in place sweeps nothing behind it and keeps the receipt.
        let linked = fixture.store()
        try await linked.open()
        #expect(try Data(contentsOf: sentinel) == original)
        #expect(try await pending(linked).contains("Audio/\(name)"))
        await linked.close()
        try manager.removeItem(at: audio)
        try manager.moveItem(at: parked, to: audio)

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await pending(reopened).isEmpty)
        #expect(!manager.fileExists(atPath: audio.appending(path: name).path))
        #expect(try Data(contentsOf: sentinel) == original)
        await reopened.close()
    }

    /// Spec "Delete then restore" and "Trashed meeting is hidden": Trash first (D6). The audio stays encrypted and
    /// playable while the meeting is in Trash, and Restore puts back the title, the transcript and the audio.
    @Test func trashKeepsTheAudioAndRestoreReturnsEverything() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date(), seconds: 2, title: "Vendor call", state: .processing)
        try await store.replaceSegments(
            meetingID: id, track: .others,
            with: [MeetingSegmentDraft(startMs: 0, endMs: 1_500, text: "The invoice is attached")],
            engine: "parakeetUltra", ms: 200)
        try await store.setMeetingState(id: id, .done)
        let kept = try await finishedMeeting(store, at: Date(), title: "Kept call")
        let record = try #require(try await store.meeting(id: id))
        let files = record.recordings.map { fixture.root.appending(path: "Audio/\($0.id).haloaudio") }
        #expect(files.count == 2)
        var blobs: [Data] = []
        var audio: [String: [Float]] = [:]
        for recording in record.recordings {
            blobs.append(try #require(try await wrappedKey(store, recordingID: recording.id)))
            audio[recording.id] = try await store.readSamples(recordingID: recording.id)
        }

        try await store.trashMeeting(id: id, at: Date())
        #expect(try await store.search(.meeting, query: "vendor").isEmpty)
        #expect(try await store.search(.meeting, query: "invoice").isEmpty)
        #expect(try await store.libraryRows(.meeting).map(\.id) == [kept])
        let trashed = try #require(try await store.meeting(id: id))
        #expect(trashed.trashedAt != nil)
        #expect(trashed.hasAudio)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 2)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        let pages = try await decryptedPages(store)
        #expect(blobs.allSatisfy { contains($0, in: pages) })
        for recording in trashed.recordings {
            #expect(try await store.readSamples(recordingID: recording.id) == audio[recording.id])
        }

        try await store.restoreMeeting(id: id, at: Date())
        #expect(try await store.search(.meeting, query: "vendor") == [id])
        #expect(try await store.search(.meeting, query: "invoice") == [id])
        #expect(Set(try await store.libraryRows(.meeting).map(\.id)) == [id, kept])
        let restored = try #require(try await store.meeting(id: id))
        #expect(restored.trashedAt == nil)
        #expect(restored.hasAudio)
        #expect(Set(restored.recordings.map(\.id)) == Set(record.recordings.map(\.id)))
        for recording in restored.recordings {
            #expect(try await store.readSamples(recordingID: recording.id) == audio[recording.id])
        }
        #expect(try await store.meetingSegments(id: id).map(\.text) == ["The invoice is attached"])
        await #expect(throws: StoreError.invalidJournal) {
            try await store.restoreMeeting(id: id, at: Date())
        }
    }

    /// Trash first (D6): the audio window keeps running in Trash. Retention expiry is not a user delete, so it
    /// crypto-shreds a trashed meeting's expired audio in place (never waiting for the 30-day purge), the shortening
    /// count includes it, and Restore returns the title and transcript without that audio.
    @Test func audioRetentionAppliesInTrash() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try meetingDate("2026-03-01T09:00:00Z")
        let id = try await finishedMeeting(store, at: start, title: "Vendor call")
        let record = try #require(try await store.meeting(id: id))
        var blobs: [Data] = []
        for recording in record.recordings {
            blobs.append(try #require(try await wrappedKey(store, recordingID: recording.id)))
        }
        try await store.trashMeeting(id: id, at: start.addingTimeInterval(6 * 86_400))
        let later = start.addingTimeInterval(8 * 86_400)
        #expect(try await store.meetingAudioCount(createdBefore: later) == 1)
        try await store.applyMeetingRetention(audioSeconds: 7 * 86_400, untilTranscribed: false, at: later)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: id) == 0)
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        let pages = try await decryptedPages(store)
        #expect(blobs.allSatisfy { !contains($0, in: pages) })
        #expect(try await store.meetingAudioCount(createdBefore: later) == 0)
        #expect(try await store.trashRows().map(\.id) == [id])

        try await store.restoreMeeting(id: id, at: later)
        let restored = try #require(try await store.meeting(id: id))
        #expect(restored.trashedAt == nil)
        #expect(restored.title == "Vendor call")
        #expect(!restored.hasAudio)
    }

    @Test func ordinarySweepExpiresCallAudioBeforeTrashPurge() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try meetingDate("2026-03-01T09:00:00Z")
        let id = try await finishedMeeting(store, at: start, title: "Vendor call")
        let daySix = start.addingTimeInterval(6 * 86_400)
        let daySeven = start.addingTimeInterval(7 * 86_400)
        try await store.applyMeetingRetention(
            track: .me, audioSeconds: 30 * 86_400, untilTranscribed: false, at: daySix)
        try await store.applyMeetingRetention(
            track: .others, audioSeconds: 7 * 86_400, untilTranscribed: false, at: daySix)
        try await store.trashMeeting(id: id, at: daySix)
        let trashed = try #require(try await store.meeting(id: id))
        let call = try #require(trashed.recordings.first { $0.track == .others })
        let callFile = fixture.root.appending(path: "Audio/\(call.id).haloaudio")
        #expect(FileManager.default.fileExists(atPath: callFile.path))

        try await store.runRetention(at: daySeven)

        #expect(!FileManager.default.fileExists(atPath: callFile.path))
        #expect(try await store.meeting(id: id)?.recordings.map(\.track) == [.me])
        #expect(try await store.trashRows().map(\.id) == [id])
    }

    /// Delete Now on a trashed meeting crypto-shreds its audio: wrapped keys gone from every decrypted page, the WAL
    /// truncated, then the files unlinked.
    @Test func deleteNowShredsATrashedMeetingsAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date(), seconds: 2, title: "Vendor call")
        let record = try #require(try await store.meeting(id: id))
        let files = record.recordings.map { fixture.root.appending(path: "Audio/\($0.id).haloaudio") }
        var blobs: [Data] = []
        for recording in record.recordings {
            blobs.append(try #require(try await wrappedKey(store, recordingID: recording.id)))
        }
        try await store.trashMeeting(id: id, at: Date())
        try await store.deleteMeetingNow(id: id)
        let counts = try await store.walTruncateCounts()
        #expect(counts.walFrameCount == 0)
        #expect(counts.checkpointedFrameCount == 0)
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let pages = try await decryptedPages(store)
        #expect(blobs.allSatisfy { !contains($0, in: pages) })
        #expect(try await store.meeting(id: id) == nil)
    }

    @Test func aJournalingMeetingCannotBeTrashedOrDeleted() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await startMeeting(store)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await store.appendMeetingAudio(id: id, track: .me, samples: sineSamples(16_000))
        await #expect(throws: StoreError.invalidJournal) {
            try await store.trashMeeting(id: id, at: Date())
        }
        await #expect(throws: StoreError.invalidJournal) {
            try await store.deleteMeetingNow(id: id)
        }
        try await store.appendMeetingAudio(id: id, track: .me, samples: sineSamples(16_000))
        try await store.finishMeetingJournal(id: id, track: .me)
        #expect(try await store.meeting(id: id)?.recordings.map(\.frameCount) == [2])
    }

    /// The library's Trash lists a trashed meeting beside notes; Restore gives Undo its change set; Empty Trash
    /// purges it (add-meeting-capture task 10.6).
    @Test func trashListsMeetingsAndEmptyTrashPurgesThem() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let named = try await finishedMeeting(store, at: Date(), title: "Vendor call")
        let untitled = try await finishedMeeting(store, at: Date(), title: nil)
        try await store.trashMeeting(id: named, at: Date())
        try await store.trashMeeting(id: untitled, at: Date())
        let rows = try await store.trashRows()
        #expect(Set(rows.map(\.id)) == [named, untitled])
        #expect(rows.allSatisfy { $0.kind == .meeting })
        #expect(rows.first { $0.id == untitled }?.title == "Meeting")
        #expect(rows.first { $0.id == named }?.title == "Vendor call")

        let changeSet = try await store.restoreMeeting(id: named, at: Date())
        #expect(!changeSet.isEmpty)
        #expect(try await store.trashRows().map(\.id) == [untitled])

        try await store.emptyTrash()
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.meeting(id: untitled) == nil)
        #expect(try await store.meeting(id: named) != nil)
    }

    @Test func undoRestoreMovesTheMeetingBackToTrashWithoutErasingAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try meetingDate("2026-03-01T09:00:00Z")
        let id = try await finishedMeeting(store, at: start, title: "Vendor call")
        let original = try #require(try await store.meeting(id: id))
        try await store.trashMeeting(id: id, at: start)
        let restore = try await store.restoreMeeting(id: id, at: start.addingTimeInterval(60))

        let undo = try await store.undoChangeSet(id: restore, at: start.addingTimeInterval(120))
        #expect(undo.keptFields.isEmpty)
        let trashed = try #require(try await store.trashRows().first)
        #expect(trashed.id == id)
        #expect(trashed.trashedAt == start)
        #expect(try await store.search(.meeting, query: "vendor").isEmpty)
        #expect(try await store.meeting(id: id)?.recordings.map(\.id) == original.recordings.map(\.id))

        let redo = try #require(undo.recordedChangeSetID)
        _ = try await store.undoChangeSet(id: redo, at: start.addingTimeInterval(180))
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.search(.meeting, query: "vendor") == [id])
    }

    @Test func deleteNowAndTheThirtyDayPurgeRemoveEverything() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try meetingDate("2026-03-01T09:00:00Z")
        var ids: [String] = []
        for title in ["Gone now", "Gone later"] {
            let id = try await finishedMeeting(store, at: start, title: title)
            try await store.insertLiveSegments(
                meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "words")],
                onSpeakers: false)
            try await store.addSpan(meetingID: id, MeetingSpan(track: nil, startMs: 0, endMs: 10, reason: .paused))
            ids.append(id)
        }
        try await store.deleteMeetingNow(id: ids[0])
        #expect(try await store.meeting(id: ids[0]) == nil)
        #expect(try await store.recordingCount(subject: .meeting, subjectID: ids[0]) == 0)

        try await store.trashMeeting(id: ids[1], at: start)
        try await store.runRetention(at: start.addingTimeInterval(29 * 86_400))
        #expect(try await store.meeting(id: ids[1]) != nil)
        try await store.runRetention(at: start.addingTimeInterval(30 * 86_400))
        #expect(try await store.meeting(id: ids[1]) == nil)
        await #expect(throws: StoreError.invalidJournal) {
            try await store.restoreMeeting(id: ids[1], at: Date())
        }

        let left = try await store.withDatabase { db in
            [
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transcript_segment") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting_span") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transcript_fts WHERE transcript_fts MATCH 'words'")
                    ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recording") ?? -1,
            ]
        }
        #expect(left == [0, 0, 0, 0])
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        let message = try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT id FROM change_set WHERE message_key = 'meeting.trash'")
        }
        #expect(try await store.changeMessage(id: try #require(message)) == "Deleted a meeting")
    }
}
