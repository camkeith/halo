import Foundation
import GRDB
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

    /// "The newest 12 of 1,140" counts what the question may read, and says nothing while the index is behind.
    @Test func aTimeCountsItsItemsOnceTheIndexIsComplete() async throws {
        try await withIndexedStore { store, _ in
            let day = try storeInstant("2026-12-01T00:00:00Z")
            let inside = day.addingTimeInterval(3_600)
            let after = day.addingTimeInterval(86_400)
            let range = DateInterval(start: day, end: after)
            let folder = try await makeFolder("House", in: store, at: inside)
            for index in 0..<3 {
                _ = try await store.createNote(
                    title: "Note \(index)", body: "Budget \(index)", folderID: index == 0 ? folder : nil, at: inside)
            }
            _ = try await store.createNote(title: "Next day", body: "Budget", at: after)
            let trashed = try await store.createNote(title: "Gone", body: "Budget", at: inside)
            try await store.trashNote(id: trashed, at: inside)
            for (text, at) in [("One.", day), ("Two.", inside), ("  ", inside), ("Three.", after)] {
                try await store.insertDictation(rawText: text, cleanedText: nil, bundleID: nil, createdAt: at)
            }
            func count(
                _ notes: RetrievalLexicalQuery.Notes, dictations: Bool, chats: Bool = false, excluding: String? = nil
            ) async throws -> Int? {
                let query = RetrievalLexicalQuery(
                    query: .init(terms: [], range: range), notes: notes, meetings: false)
                return try await store.evidenceItems(
                    in: range, query: notes == .none ? nil : query, dictations: dictations, chats: chats,
                    excluding: excluding)
            }
            #expect(try await count(.all, dictations: true) == nil)
            #expect(try await count(.none, dictations: true) == 2)
            try await drain(store)
            #expect(try await count(.all, dictations: true) == 5)
            #expect(try await count(.all, dictations: false) == 3)
            #expect(try await count(.folders([folder]), dictations: false) == 1)
            var chats: [String] = []
            for (words, at) in [("First chat", inside), ("Second chat", inside), ("Later chat", after)] {
                let chat = AskThread.start(text: words, lookIn: AskScope(shipped: [.chats]), at: at)
                try await store.createConversation(
                    id: chat.id, firstVersion: try #require(chat.selectedPath().first), attachments: [], at: at)
                chats.append(chat.id)
            }
            #expect(try await count(.none, dictations: false, chats: true) == 2)
            #expect(try await count(.none, dictations: true, chats: true, excluding: chats[0]) == 3)
        }
    }

    /// A word that is common outside the folder and rare in it decides inside it only when the folder is counted alone.
    @Test func aWordIsWeighedByHowRareItIsInTheChosenFolder() async throws {
        try await withIndexedStore { store, _ in
            let now = try storeInstant("2026-12-01T09:00:00Z")
            let folder = try await makeFolder("House", in: store, at: now)
            for index in 0..<30 {
                _ = try await store.createNote(title: "Out \(index)", body: "The budget again.", at: now)
            }
            for index in 0..<8 {
                _ = try await store.createNote(
                    title: "Gasket \(index)", body: "The gasket again.", folderID: folder, at: now)
            }
            let budget = try await store.createNote(
                title: "Money", body: "The budget there.", folderID: folder, at: now)
            try await drain(store)
            func first(_ statistics: RetrievalLexicalQuery.Statistics) async throws -> [String] {
                let query = RetrievalLexicalQuery(
                    query: .init(terms: [.init(text: "budget"), .init(text: "gasket")]), notes: .folders([folder]),
                    meetings: false, statistics: statistics)
                return try await store.retrievalLexicalPage(query, limit: 64).passages.map(\.sourceID)
            }
            let library = try await first(.library)
            let scope = try await first(.scope)
            #expect(library.count == 9 && library.last == budget)
            #expect(scope.first == budget)
            #expect(Set(scope) == Set(library))
        }
    }

    /// Both ways of counting agree with a plain BM25 over the passages, and paging loses and repeats nothing.
    @Test(arguments: 1...6) func bothStatisticsMatchAScalarReference(seed: UInt64) async throws {
        try await withIndexedStore { store, _ in
            let now = try storeInstant("2026-12-01T09:00:00Z")
            let folder = try await makeFolder("House", in: store, at: now)
            var random = SeededGenerator(seed: seed)
            let words = ["budget", "gasket", "roof", "promise", "promised", "promises", "tile", "tile", "drain"]
            for index in 0..<40 {
                let body = (0..<Int.random(in: 1...12, using: &random)).map { _ in words.randomElement(using: &random)!
                }
                _ = try await store.createNote(
                    title: "Note \(index)", body: body.joined(separator: " "),
                    folderID: Int.random(in: 0..<Int(seed + 1), using: &random) == 0 ? folder : nil,
                    at: now.addingTimeInterval(Double(index % 4)))
            }
            _ = try await store.createNote(title: "Always", body: "budget roof", folderID: folder, at: now)
            _ = try await store.createNote(title: "Twin", body: "budget roof", folderID: folder, at: now)
            try await drain(store)
            let terms: [AskQuery.Term] = [
                .init(text: "budget"), .init(text: "gasket"), .init(text: "promised", prefix: "promis"),
            ]
            for statistics in [RetrievalLexicalQuery.Statistics.library, .scope] {
                let query = RetrievalLexicalQuery(
                    query: .init(terms: terms), notes: .folders([folder]), meetings: false, statistics: statistics)
                let (rows, reference) = try await store.withDatabase { db in
                    let plan = try #require(try RetrievalLexicalPlan(query))
                    let rows = try plan.rows(in: db, limit: 64).map { row -> (Int64, Double, String) in
                        (row["id"], row["score"], row["observed_at"])
                    }
                    return (rows, try Self.reference(db, folder: folder, scoped: statistics == .scope))
                }
                #expect(Set(rows.map(\.0)) == Set(reference.keys))
                for row in rows {
                    let expected = try #require(reference[row.0])
                    #expect(abs(row.1 - expected) <= 1e-9 * max(1, abs(expected)), "\(statistics)")
                }
                // Best first, then the newest, then the first stored.
                for (one, next) in zip(rows, rows.dropFirst()) {
                    #expect(one.1 <= next.1)
                    if one.1 == next.1 { #expect(one.2 == next.2 ? one.0 < next.0 : one.2 > next.2) }
                }
                let whole = try await store.retrievalLexicalPage(query, limit: 64).passages.map(\.sourceID)
                var paged: [String] = []
                var cursor: RetrievalLexicalCursor?
                repeat {
                    let page = try await store.retrievalLexicalPage(query, after: cursor, limit: 3)
                    paged += page.passages.map(\.sourceID)
                    cursor = page.next
                } while cursor != nil
                #expect(paged == whole && whole.count == rows.count)
            }
        }
    }

    /// BM25 (k1 1.2, b 0.75) written out over the stored passages, with each word's weight counted in the folder or in
    /// the whole library.
    private static func reference(_ db: Database, folder: String, scoped: Bool) throws -> [Int64: Double] {
        let all = try Row.fetchAll(
            db, sql: "SELECT c.id, c.body, n.folder_id FROM retrieval_chunk AS c JOIN note AS n ON n.id = c.note_id"
        ).map { row -> (id: Int64, words: [String], inside: Bool) in
            let body: String = row["body"]
            return (
                row["id"], body.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init),
                (row["folder_id"] as String?) == folder
            )
        }
        let average = Double(all.reduce(0) { $0 + $1.words.count }) / Double(all.count)
        let searched: [(String) -> Bool] = [
            { $0 == "budget" }, { $0 == "gasket" }, { $0 == "promised" }, { $0.hasPrefix("promis") },
        ]
        var scores: [Int64: Double] = [:]
        for matches in searched {
            let counted = scoped ? all.filter(\.inside) : all
            let found = Double(counted.count { $0.words.contains(where: matches) })
            let share = (Double(counted.count) - found + 0.5) / (found + 0.5)
            let weight = scoped ? log(1 + share) : (share > 1 ? log(share) : 1e-6)
            for passage in all where passage.inside {
                let count = Double(passage.words.count(where: matches))
                guard count > 0 else { continue }
                let length = 1 - 0.75 + 0.75 * Double(passage.words.count) / average
                scores[passage.id, default: 0] -= weight * count * 2.2 / (count + 1.2 * length)
            }
        }
        return scores
    }

    private func makeFolder(_ name: String, in store: LocalStore, at now: Date) async throws -> String {
        try await store.createFolder(name: name, parentID: nil, at: now)
        return try #require(try await store.folders().first { $0.name == name }).id
    }

    private func noteQuery(
        _ word: String, range: DateInterval? = nil, history: RetrievalLexicalQuery.History = .current
    ) -> RetrievalLexicalQuery {
        RetrievalLexicalQuery(
            query: .init(terms: [.init(text: word)], range: range), notes: .all, meetings: false, history: history)
    }

    private func drain(_ store: LocalStore) async throws {
        for _ in 0..<1_000 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Retrieval fixture did not drain")
    }
}
