import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct DictationRecordTests {
    @Test func storedTextMatchesCopyAndHistoryPreviews() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let words = "  cafe\u{301}\r\n"
        let cases: [(raw: String, cleaned: String?, corrected: String?, undone: Bool, expected: String)] = [
            (words, "\t", nil, false, words),
            ("raw", words, nil, false, words),
            ("raw", words, "", false, ""),
            ("raw", words, " \r\n\t", true, ""),
            ("raw", "clean", words, true, words),
            (words, "clean", nil, true, words),
            ("\t", "clean", nil, true, ""),
            (" \r\n", nil, nil, false, ""),
            ("raw", "\u{a0}", nil, false, "\u{a0}"),
        ]
        for entry in cases {
            let id = try await store.insertDictation(
                rawText: entry.raw, cleanedText: entry.cleaned, bundleID: nil, createdAt: .now)
            try await store.setCorrectedText(id: id, text: entry.corrected)
            try await store.setAIEditUndone(id: id, entry.undone)
            let record = try #require(try await store.dictation(id: id))
            let summary = try #require(try await store.dictationSummary(id: id))
            let payload = try #require(try await store.dictationTexts(ids: [id])[id])
            let library = try #require(try await store.dictationPreviewRows(ids: [id])[id])
            #expect(Array(record.shownText.utf8) == Array(entry.expected.utf8))
            #expect(Array(summary.preview.utf8) == Array(entry.expected.utf8))
            #expect(Array(payload.utf8) == Array(entry.expected.utf8))
            #expect(library.hasCopyText == !entry.expected.isEmpty)
            #expect(summary.hasCopyText == library.hasCopyText)
            #expect(summary.shownEqualsRaw == (entry.expected == entry.raw))
            #expect(record.rawText == entry.raw && record.cleanedText == (entry.cleaned ?? entry.raw))
            #expect(record.correctedText == entry.corrected)
            if entry.cleaned == "\t" { #expect(!summary.cleanedDiffers) }
        }
    }

    @Test func copyAvailabilityUsesFullSavedText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertDictation(rawText: "raw", cleanedText: "clean", bundleID: nil, createdAt: .now)
        try await store.setCorrectedText(id: id, text: " \r\n\t")
        let blank = try #require(try await store.dictationSummaries(before: nil, limit: 4).first)
        #expect(blank.preview.isEmpty && !blank.hasCopyText)
        #expect(try await store.dictationTexts(ids: [id])[id] == "")

        let padded = String(repeating: " ", count: 201) + "saved correction"
        try await store.setCorrectedText(id: id, text: padded)
        let beyondPreview = try #require(try await store.dictationSummaries(before: nil, limit: 4).first)
        #expect(beyondPreview.preview == String(repeating: " ", count: 200))
        #expect(beyondPreview.hasCopyText)
        #expect(try await store.dictationTexts(ids: [id])[id] == padded)
    }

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

    @Test func sameSecondFieldChangesStayInSessionOrderAcrossPagesAndReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        // UUID order would put the standalone row between the two confirmed members.
        let ids = ["1", "f", "2", "3"].map { UUID(uuidString: "00000000-0000-4000-8000-00000000000" + $0)! }
        let base = Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate))
        let starts = [0.9, 1.1, 1.8, 2.1].map { base.addingTimeInterval($0) }
        let pair = UUID()
        let groups = [pair, pair, UUID(), UUID()]
        for index in ids.indices {
            try await beginJournal(store, id: ids[index], at: starts[index])
            try await store.finishDictationJournal(id: ids[index], text: textFields("session \(index)"))
            try await store.setDictationOutcome(id: ids[index], .inserted, fieldGroupID: groups[index])
        }

        let expected = ids.reversed().map(LocalStore.key)
        let before = try await store.dictationSummaries(before: nil, limit: ids.count)
        #expect(before.map(\.id) == expected)
        #expect(before.map(\.createdAt) == Array(starts.reversed()))
        #expect(before.map(\.fieldGroupID) == Array(groups.reversed()))
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        for size in [1, 2] {
            var paged: [DictationSummary] = []
            for _ in stride(from: 0, to: ids.count, by: size) {
                let page = try await reopened.dictationSummaries(before: paged.last, limit: size)
                try #require(page.count == size)
                paged += page
            }
            #expect(paged == before)
            #expect(try await reopened.dictationSummaries(before: paged.last, limit: size).isEmpty)
        }
        #expect(try await reopened.dictation(id: expected[0])?.createdAt == starts[3])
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

    /// Retry then Restore keeps the cleanup (QA F2): the cleaned text, the cleanup model and time, and the Undo AI
    /// Edit choice come back, not the raw words; a second Restore brings back the retry exactly.
    @Test func retryThenRestoreKeepsTheCleanedText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let session = UUID()
        let id = LocalStore.key(session)
        try await beginJournal(store, id: session)
        try await appendInChunks(store, id: session, samples: sineSamples(16_000))
        var cleaned = textFields("um so the meeting is at three")
        cleaned.cleanedText = "So the meeting is at 3."
        cleaned.cleanupModel = "s1-mini-q4km"
        cleaned.cleanupMilliseconds = 140
        try await store.finishDictationJournal(id: session, text: cleaned)
        var retried = textFields("so the meeting is at three", engine: "parakeetV2")
        retried.cleanedText = "So the meeting is at three."
        retried.cleanupModel = "rules"
        retried.cleanupMilliseconds = 2
        try await store.retryDictation(id: id, fields: retried)
        try await store.setAIEditUndone(id: id, true)

        #expect(try await store.restorePreviousTranscript(id: id))
        let restored = try #require(try await store.dictation(id: id))
        #expect(restored.shownText == "So the meeting is at 3.")
        #expect(restored.rawText == "um so the meeting is at three")
        #expect(restored.cleanupModel == "s1-mini-q4km")
        #expect(restored.cleanupMilliseconds == 140)
        #expect(!restored.aiEditUndone)
        #expect(restored.engine == "parakeetUltra")
        #expect(try await store.search(.dictation, query: "3") == [id])

        #expect(try await store.restorePreviousTranscript(id: id))
        let again = try #require(try await store.dictation(id: id))
        #expect(again.rawText == "so the meeting is at three")
        #expect(again.cleanedText == "So the meeting is at three.")
        #expect(again.cleanupModel == "rules")
        #expect(again.cleanupMilliseconds == 2)
        #expect(again.aiEditUndone)
        #expect(again.engine == "parakeetV2")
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

        let live = UUID()
        try await beginJournal(store, id: live)
        let deleted = try await store.deleteAllDictations()
        #expect(deleted == [first, session.uuidString.lowercased()])
        #expect(try await store.dictation(id: live.uuidString.lowercased())?.state == .recording)
        #expect(try await store.dictationSummaries(before: nil, limit: 10).isEmpty)
        #expect(try await store.meetingTitle(id: meeting) == "Standup")
        #expect(try await store.noteBody(id: note) == "keep me\n")
        #expect(regularFiles(under: fixture.root.appending(path: "Audio")).isEmpty)
        let recordings = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recording") ?? -1
        }
        #expect(recordings == 1)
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
