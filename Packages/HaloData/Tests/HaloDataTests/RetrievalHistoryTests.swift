import Foundation
import HaloCore
import Testing

@testable import HaloData

/// History cases from the first retrieval prototype, against the stored index.
@Suite struct RetrievalHistoryTests {
    @Test func asOfKeepsTheEarlierRevisionsTaintWhenOnlyTaintChanged() async throws {
        try await withIndexedStore { store, _ in
            let observed = try storeInstant("2026-03-08T08:00:00Z")
            let cutoff = try storeInstant("2026-03-09T07:00:00Z")
            let text = "cobalt retained"
            let note = try await store.createNote(title: "Plan", body: text, at: observed)
            let imported = TaintRun(start: 0, end: 6, label: .thirdParty)
            try await store.commitNote(
                id: note, title: "Plan", body: text, author: .owner, runs: [imported], at: cutoff)
            try await drain(store)

            let current = try #require(try await search(store, "cobalt").first)
            #expect(current.taint == .thirdParty)
            #expect(current.observedAt == observed)
            let earlier = try await search(store, "cobalt", history: .asOf(cutoff.addingTimeInterval(-0.001)))
            #expect(earlier.map(\.text) == [text])
            #expect(earlier.first?.taint == .firstParty)
            #expect(earlier.first?.version != current.version)
        }
    }

    @Test func asOfAndTheEvidenceWindowAreSeparateClocks() async throws {
        try await withIndexedStore { store, _ in
            let observed = try storeInstant("2026-03-08T08:00:00Z")
            let cutoff = try storeInstant("2026-03-09T07:00:00Z")
            let revision = cutoff.addingTimeInterval(-1)
            let text = "# Budget\ncobalt plan\n"
            let note = try await store.createNote(title: "Plan", body: text, at: observed)
            try await store.commitNote(
                id: note, title: "Plan", body: text + "# Notes\nBefore the cutoff\n", author: .owner, at: revision)
            try await store.commitNote(id: note, title: "Plan", body: "cobalt reversal", author: .owner, at: cutoff)
            let addendum = try await store.createNote(title: "Addendum", body: "cobalt addendum", at: revision)
            _ = try await store.createNote(title: "New", body: "cobalt new note", at: cutoff)
            try await drain(store)

            let asOf = RetrievalLexicalQuery.History.asOf(cutoff.addingTimeInterval(-0.001))
            let firstHour = DateInterval(start: observed, duration: 3_600)
            let scoped = try await search(store, "cobalt", range: firstHour, history: asOf)
            #expect(scoped.map(\.sourceID) == [note])
            #expect(scoped.first?.validFrom == revision)
            #expect(scoped.first?.observedAt == observed)
            #expect(scoped.first?.text.contains("cobalt plan") == true)
            let all = try await search(store, "cobalt", history: asOf)
            #expect(Set(all.map(\.sourceID)) == [note, addendum])
        }
    }

    @Test func aLaterTitleOrSectionDoesNotEnterAnEarlierWindow() async throws {
        try await withIndexedStore { store, _ in
            let start = try storeInstant("2026-12-01T09:00:00Z")
            let end = start.addingTimeInterval(3_600)
            let window = DateInterval(start: start, end: end)
            let text = "# Decision\n🚀 cobalt plan\n"
            let hit = try await store.createNote(title: "Original", body: text, at: start)
            let other = try await store.createNote(title: "Side note", body: "# Status\nNothing\n", at: start)
            try await drain(store)
            let before = try await search(store, "cobalt", range: window)
            #expect(before.map(\.sourceID) == [hit])

            try await store.commitNote(id: hit, title: "cobalt cobalt", body: text, author: .owner, at: end)
            try await store.commitNote(
                id: other, title: "cobalt",
                body: "# Status\nNothing\n# Late\n" + String(repeating: "cobalt ", count: 200), author: .owner, at: end)
            try await drain(store)
            let after = try await search(store, "cobalt", range: window)
            #expect(after.map(\.sourceID) == [hit])
            #expect(after.map(\.text) == before.map(\.text))
            #expect(after.first?.observedAt == start)
        }
    }

    @Test func textWrittenAgainAfterItsHistoryIsRemovedGetsANewDate() async throws {
        try await withIndexedStore { store, _ in
            let dates = (0..<4).map { Date(timeIntervalSince1970: 1_800_000_000 + Double($0) * 3_600) }
            let note = try await store.createNote(title: "Plan", body: "cobalt", at: dates[0])
            try await store.commitNote(id: note, title: "Plan", body: "nickel", author: .owner, at: dates[1])
            try await drain(store)
            let removed = try #require(try await search(store, "cobalt", history: .includeEarlier).first)
            try await store.removeNoteHistory(id: note)
            #expect(try await search(store, "cobalt", history: .includeEarlier).isEmpty)
            #expect(try await store.revalidateRetrievalCitation(removed.citation) == nil)

            try await store.commitNote(id: note, title: "Plan", body: "cobalt", author: .owner, at: dates[2])
            try await drain(store)
            let again = try #require(try await search(store, "cobalt").first)
            #expect(again.observedAt == dates[2])
            #expect(try await store.revalidateRetrievalCitation(removed.citation) == nil)
        }
    }

    private func search(
        _ store: LocalStore, _ word: String, range: DateInterval? = nil,
        history: RetrievalLexicalQuery.History = .current
    ) async throws -> [RetrievalPassage] {
        try await store.retrievalLexicalPage(
            RetrievalLexicalQuery(
                query: .init(terms: [.init(text: word)], range: range), notes: .all, meetings: false, history: history)
        ).passages
    }

    private func drain(_ store: LocalStore) async throws {
        for _ in 0..<32 {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Retrieval fixture did not drain")
    }
}
