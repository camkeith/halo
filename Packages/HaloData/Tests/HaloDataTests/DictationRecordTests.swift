import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct DictationRecordTests {
    @Test func summariesPageNewestFirst() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.withWrite { db in
            for index in 0..<450 {
                let stamp = StoreTime.string(from: base.addingTimeInterval(Double(index)))
                try db.execute(
                    sql: """
                        INSERT INTO dictation (id, created_at, expires_at, raw_text, cleaned_text)
                        VALUES (?, ?, ?, ?, NULL)
                        """,
                    arguments: [String(format: "d%04d", index), stamp, StoreTime.forever, "row \(index)"])
            }
        }
        var pages: [[DictationSummary]] = []
        var cursor: DictationSummary?
        repeat {
            let page = try await store.dictationSummaries(before: cursor, limit: 200)
            if page.isEmpty { break }
            pages.append(page)
            cursor = page.last
        } while true
        #expect(pages.map(\.count) == [200, 200, 50])
        let ids = pages.flatMap { $0.map(\.id) }
        #expect(ids == (0..<450).reversed().map { String(format: "d%04d", $0) })
    }

    @Test func summariesInAnIntervalOldestFirst() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.withWrite { db in
            for (index, offset) in [-1.0, 0, 30, 3_599.5, 3_600].enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO dictation (id, created_at, expires_at, raw_text, cleaned_text, state)
                        VALUES (?, ?, ?, ?, NULL, ?)
                        """,
                    arguments: [
                        "d\(index)", StoreTime.string(from: base.addingTimeInterval(offset)), StoreTime.forever,
                        "row \(index)", index == 2 ? "recording" : "done",
                    ])
            }
        }
        let rows = try await store.dictationSummaries(in: DateInterval(start: base, duration: 3_600))
        // The start is included, the end excluded, and a live recording is not listed.
        #expect(rows.map(\.id) == ["d1", "d3"])
    }

    @Test func previewFollowsTheShownText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let raw = String(repeating: "a", count: 300)
        let cleaned = String(repeating: "b", count: 300)
        let id = try await store.insertDictation(rawText: raw, cleanedText: cleaned, bundleID: nil, createdAt: Date())
        let cleanedRow = try #require(try await store.dictationSummaries(before: nil, limit: 10).first)
        #expect(cleanedRow.preview == String(repeating: "b", count: 200))
        #expect(!cleanedRow.shownEqualsRaw)
        #expect(cleanedRow.cleanedDiffers && !cleanedRow.aiEditUndone && !cleanedRow.hasAudio)
        try await store.setAIEditUndone(id: id, true)
        let rawRow = try #require(try await store.dictationSummaries(before: nil, limit: 10).first)
        #expect(rawRow.preview == String(repeating: "a", count: 200))
        #expect(rawRow.shownEqualsRaw)
        #expect(rawRow.cleanedDiffers && rawRow.aiEditUndone)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        let record = try #require(try await reopened.dictation(id: id))
        #expect(record.aiEditUndone)
        #expect(record.shownText == raw)
    }

    @Test func retryKeepsThePreviousTranscript() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let session = UUID()
        let id = LocalStore.key(session)
        try await beginJournal(store, id: session)
        try await appendInChunks(store, id: session, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: session, text: textFields("zebra quartz"))
        let summary = try #require(try await store.dictationSummaries(before: nil, limit: 10).first)
        #expect(summary.hasAudio)
        #expect(summary.engine == "parakeetUltra")
        #expect(summary.language == "en")
        try await store.retryDictation(id: id, fields: textFields("violet harbor", engine: "parakeetV2"))
        #expect(try await store.search(.dictation, query: "violet") == [id])
        #expect(try await store.search(.dictation, query: "zebra").isEmpty)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let retried = try #require(try await reopened.dictation(id: id))
        #expect(retried.rawText == "violet harbor")
        #expect(retried.cleanedText == "violet harbor")
        #expect(retried.engine == "parakeetV2")
        #expect(retried.previousText == "zebra quartz")
        #expect(retried.previousEngine == "parakeetUltra")
        #expect(try await reopened.restorePreviousTranscript(id: id))
        let restored = try #require(try await reopened.dictation(id: id))
        #expect(restored.rawText == "zebra quartz")
        #expect(restored.cleanedText == "zebra quartz")
        #expect(restored.engine == "parakeetUltra")
        #expect(restored.previousText == "violet harbor")
        #expect(try await reopened.search(.dictation, query: "zebra") == [id])
        #expect(try await reopened.search(.dictation, query: "violet").isEmpty)

        try await reopened.deleteDictation(id: id)
        #expect(try await reopened.dictation(id: id) == nil)
        #expect(!contains(Data("violet harbor".utf8), in: try await decryptedPages(reopened)))
        #expect(!contains(Data("zebra quartz".utf8), in: try await decryptedPages(reopened)))
        #expect(!(try await reopened.restorePreviousTranscript(id: id)))
    }

    @Test func deleteAllKeepsMeetingsAndNotes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.insertDictation(rawText: "one", cleanedText: nil, bundleID: nil, createdAt: Date())
        _ = try await store.writeRecording(subject: .dictation, subjectID: first, samples: [0.1], createdAt: Date())
        let session = UUID()
        try await beginJournal(store, id: session)
        try await appendInChunks(store, id: session, samples: sineSamples(20_000))
        try await store.finishDictationJournal(id: session, text: textFields("two"))
        let meeting = try await store.insertMeeting(title: "Standup", createdAt: Date())
        let note = try await store.insertNote(title: nil, body: "keep me\n", createdAt: Date())
        #expect(try await store.dictationCount(createdBefore: Date().addingTimeInterval(60)) == 2)
        #expect(try await store.dictationAudioCount(createdBefore: Date().addingTimeInterval(60)) == 2)

        try await store.deleteAllDictations()
        #expect(try await store.dictationSummaries(before: nil, limit: 10).isEmpty)
        #expect(try await store.meetingTitle(id: meeting) == "Standup")
        #expect(try await store.noteBody(id: note) == "keep me\n")
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        let recordings = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recording") ?? -1
        }
        #expect(recordings == 0)
    }

    @Test func appendDuringALongReadKeepsFramesIntact() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let owner = try await store.insertDictation(rawText: "long", cleanedText: nil, bundleID: nil, createdAt: Date())
        let long = sineSamples(60 * 16_000)
        let longID = try await store.writeRecording(
            subject: .dictation, subjectID: owner, samples: long, createdAt: Date())
        let session = UUID()
        try await beginJournal(store, id: session)
        let journal = sineSamples(40_000).map { $0 * 0.25 }
        async let read = store.readSamples(recordingID: longID)
        async let appended: Void = appendInChunks(store, id: session, samples: journal)
        let (readBack, _) = try await (read, appended)
        #expect(readBack == long)
        try await store.finishDictationJournal(id: session, text: textFields("during read"))
        let recordingID = try #require(try await store.dictation(id: LocalStore.key(session))?.recordingID)
        #expect(try await store.readSamples(recordingID: recordingID) == journal)
    }
}
