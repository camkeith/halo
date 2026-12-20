import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct RetrievalLexicalSearchTests {
    @Test func millisecondBoundsAgreeWithStoredInstants() throws {
        let second = try storeInstant("2026-12-03T09:00:00Z")
        for offset in 0..<1_000 {
            let instant = second.addingTimeInterval(Double(offset) / 1_000)
            let stamp = "2026-12-03T09:00:00." + String(format: "%03d", offset) + "Z"
            #expect(StoreTime.retrievalStamp(from: instant, rounding: .up) == stamp)
            #expect(StoreTime.retrievalStamp(from: instant, rounding: .down) == stamp)
            #expect(StoreTime.retrievalStamp(from: instant.addingTimeInterval(0.0005), rounding: .down) == stamp)
        }
    }

    @Test func folderScopeAppliesBeforeTheLimitAndCursorCannotLeaveIt() async throws {
        try await withIndexedStore { store, _ in
            let now = try storeInstant("2026-12-01T09:00:00Z")
            try await store.createFolder(name: "Work", parentID: nil, at: now)
            let root = try #require(try await store.folders().first { $0.name == "Work" }).id
            try await store.createFolder(name: "Project", parentID: root, at: now)
            let child = try #require(try await store.folders().first { $0.name == "Project" }).id
            let first = try await store.createNote(title: "Root", body: "Juniper budget", folderID: root, at: now)
            let second = try await store.createNote(title: "Child", body: "Juniper budget", folderID: child, at: now)
            _ = try await store.createNote(
                title: "Outside", body: "Juniper Juniper Juniper Juniper", at: now)
            try await drain(store)

            let request = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "Juniper")]), notes: .folders([root]), meetings: false)
            let page1 = try await store.retrievalLexicalPage(request, limit: 1)
            let cursor = try #require(page1.next)
            let page2 = try await store.retrievalLexicalPage(request, after: cursor, limit: 1)
            #expect(page1.passages.count == 1)
            #expect(page2.passages.count == 1)
            #expect(Set((page1.passages + page2.passages).map(\.sourceID)) == [first, second])
            #expect(page2.next == nil)

            let all = RetrievalLexicalQuery(query: request.query, notes: .all, meetings: false)
            await #expect(throws: StoreError.conflict) {
                try await store.retrievalLexicalPage(all, after: cursor)
            }
            let passage = try #require(page1.passages.first)
            #expect(try await store.revalidateRetrievalCitation(passage.citation)?.text == passage.text)
            try await store.fileNotes(ids: [passage.sourceID], folderID: nil, at: now)
            #expect(try await store.revalidateRetrievalCitation(passage.citation) == nil)
            #expect(try await store.retrievalLexicalPage(request).passages.count == 1)
            await store.close()
            try await store.open()
            await #expect(throws: StoreError.conflict) {
                try await store.retrievalLexicalPage(request, after: cursor)
            }
        }
    }

    @Test func notesHaveHalfOpenValidityAndFirstWrittenTimes() async throws {
        try await withIndexedStore { store, _ in
            let monday = try storeInstant("2026-12-01T09:00:00Z")
            let friday = try storeInstant("2026-12-05T09:00:00Z")
            let id = try await store.createNote(title: "Plan", body: "# Route\nRail budget\n", at: monday)
            try await drain(store)
            let yesterday = try await store.retrievalLexicalPage(noteQuery("Rail")).passages
            let original = try #require(yesterday.first)
            try await store.commitNote(
                id: id, title: "Plan", body: "# Route\nAir budget\n\n# Reply\nFriday memo\n", author: .owner, at: friday
            )
            try await drain(store)
            #expect(try await store.retrievalLexicalPage(noteQuery("Rail")).passages.isEmpty)
            #expect(try await store.revalidateRetrievalCitation(original.citation) == nil)

            let earlier = try await store.retrievalLexicalPage(noteQuery("Rail", history: .includeEarlier)).passages
            let historical = try #require(earlier.first)
            #expect(historical.validUntil == friday)
            #expect(historical.version == original.version)
            let previous = noteQuery("Rail", history: .asOf(friday.addingTimeInterval(-0.001)))
            #expect(try await store.retrievalLexicalPage(previous).passages.count == 1)
            #expect(try await store.retrievalLexicalPage(noteQuery("Rail", history: .asOf(friday))).passages.isEmpty)
            #expect(try await store.retrievalLexicalPage(noteQuery("Air", history: .asOf(friday))).passages.count == 1)

            let onlyFriday = DateInterval(start: friday, duration: 60)
            #expect(try await store.retrievalLexicalPage(noteQuery("Memo", range: onlyFriday)).passages.count == 1)
            let onlyMonday = DateInterval(start: monday, duration: 60)
            #expect(try await store.retrievalLexicalPage(noteQuery("Memo", range: onlyMonday)).passages.isEmpty)
            try await store.trashNote(id: id, at: friday)
            #expect(try await store.revalidateRetrievalCitation(historical.citation) == nil)
            try await store.restoreNote(id: id, at: friday)
            #expect(try await store.revalidateRetrievalCitation(historical.citation) == nil)
            try await store.deleteNoteNow(id: id)
            #expect(try await store.retrievalLexicalPage(noteQuery("Rail", history: .includeEarlier)).passages.isEmpty)
        }
    }

    @Test func meetingWindowsKeepOnlyEligibleTurnsAndInvalidateAfterRedaction() async throws {
        try await withIndexedStore { store, _ in
            let start = try storeInstant("2026-12-03T09:00:00Z")
            let meeting = try await finishedMeeting(store, at: start)
            try await store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [
                    .init(startMs: 111, endMs: 112, text: "Private first"),
                    .init(startMs: 112, endMs: 112, text: "🚀 visible"),
                ],
                engine: "test", ms: 1)
            try await drain(store)
            let boundary = start.addingTimeInterval(0.112)
            let range = DateInterval(start: boundary, end: start.addingTimeInterval(0.113))
            let outside = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "Private")], range: range), notes: .none, meetings: true)
            #expect(try await store.retrievalLexicalPage(outside).passages.isEmpty)
            let any = RetrievalLexicalQuery(query: .init(terms: [], range: range), notes: .none, meetings: true)
            let passage = try #require(try await store.retrievalLexicalPage(any).passages.first)
            #expect(passage.text == "🚀 visible")
            let inside = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "visible")], range: range), notes: .none, meetings: true)
            #expect(try await store.retrievalLexicalPage(inside).passages.map(\.text) == ["🚀 visible"])
            #expect(passage.taint == .mixed)
            let anchor = try #require(passage.anchors.first)
            #expect(anchor.sourceRange == 0..<passage.text.utf16.count)
            #expect(anchor.passageRange == anchor.sourceRange)
            guard case .block(let block, .others, .mixed) = anchor.location else {
                Issue.record("Missing exact Others anchor")
                return
            }
            let before = RetrievalLexicalQuery(
                query: .init(terms: [.init(text: "Private")]), notes: .none, meetings: true,
                history: .asOf(start.addingTimeInterval(0.1115)))
            #expect(try await store.retrievalLexicalPage(before).passages.isEmpty)
            try await store.redactMeetingSegment(meetingID: meeting, segmentID: block)
            #expect(try await store.revalidateRetrievalCitation(passage.citation) == nil)
            try await drain(store)
            #expect(try await store.retrievalLexicalPage(any).passages.isEmpty)
        }
    }

    @Test func notePassagePreservesThirdPartyUTF16Provenance() async throws {
        try await withIndexedStore { store, _ in
            let now = try storeInstant("2026-12-01T09:00:00Z")
            let text = "🚀 Juniper"
            let imported = TaintRun(start: 3, end: text.utf16.count, label: .thirdParty)
            let note = try await store.createNote(title: "Import fixture", body: text, runs: [imported], at: now)
            try await drain(store)
            let passage = try #require(try await store.retrievalLexicalPage(noteQuery("Juniper")).passages.first)
            #expect(passage.sourceID == note)
            #expect(passage.taint == .thirdParty)
            let anchor = try #require(passage.anchors.first)
            #expect(anchor.sourceRange == 0..<text.utf16.count)
            if case .section(0, _, let provenance) = anchor.location {
                #expect(provenance == [imported])
            } else {
                Issue.record("Missing section provenance")
            }
        }
    }

    private func noteQuery(
        _ word: String, range: DateInterval? = nil, history: RetrievalLexicalQuery.History = .current
    ) -> RetrievalLexicalQuery {
        RetrievalLexicalQuery(
            query: .init(terms: [.init(text: word)], range: range), notes: .all, meetings: false, history: history)
    }

    private func drain(_ store: LocalStore) async throws {
        for _ in 0..<32 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Retrieval fixture did not drain")
    }
}
