import Foundation
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphFindTests {
    @Test func retainsEveryScopedDuplicateInOrder() async throws {
        let nodes = (0...200).map { index in
            GraphNodeSummary(
                id: String(index), kind: index == 200 ? .person : .note, title: "Café", taint: .firstParty)
        }
        let request = GraphFind("  AFÉ\n", presentationID: UUID())
        let results = try await request.matches(in: nodes) {}
        #expect(results == nodes)
        let narrowed = GraphFind("cafe", presentationID: request.presentationID)
        let scoped = try await narrowed.matches(in: [nodes[200]]) {}
        #expect(scoped == [nodes[200]])
    }

    @Test func confirmedAliasesKeepAmbiguousOwnersInSnapshotOrder() async throws {
        let person = GraphNodeSummary(id: "p", kind: .person, title: "Ada", taint: .firstParty)
        let note = GraphNodeSummary(id: "n", kind: .note, title: "Café", taint: .firstParty)
        let company = GraphNodeSummary(id: "c", kind: .organization, title: "Café Co", taint: .firstParty)
        let nodes = [person, note, company]
        let ids = await GraphSectionModel.ownerIDs(in: nodes)
        #expect(ids == ["p", "c"])
        let aliases = ["p": ["Café Ada", "Cafe A"], "c": ["Cafe"], "excluded": ["Cafe"]]
        let request = GraphFind("CAFE", presentationID: UUID())
        let results = try await request.matches(in: nodes, aliases: aliases) {}
        #expect(results == nodes)
        let narrowed = try await request.matches(in: [note], aliases: aliases) {}
        #expect(narrowed == [note])
    }

    @Test func committedModelIncludesAliasesOnlyForEligibleOwnersAtTheSelectedTime() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let namedAt = start.addingTimeInterval(60)
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Morgan", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: start).identity
        let unrelated = try await store.createGraphIdentity(kind: .person, displayName: "Other", at: start).identity
        _ = try await store.createWorksAt(
            person: person, company: company, start: .init(instant: start, zone: "UTC", precision: .instant),
            at: start)
        _ = try await store.confirmGraphAlias("Tay", for: person, at: namedAt)
        _ = try await store.confirmGraphAlias("Tay", for: unrelated, at: namedAt)

        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        var request = GraphSectionModel.Request(
            query: "", tagPaths: [], includeNotes: false, includeMeetings: false, ownerIdentities: true,
            calendar: .current, time: .asOf(start))
        func content() -> GraphSectionModel.Content? {
            guard case .ready(let result) = model.phase(for: request) else { return nil }
            return result
        }

        let beforeTime = Task { [request] in await model.observe(request) }
        defer { beforeTime.cancel() }
        try await waitUntil { content()?.nodes.count == 2 }
        #expect(content()?.aliases.isEmpty == true)
        beforeTime.cancel()
        request.time = .asOf(namedAt)
        let exactTime = Task { [request] in await model.observe(request) }
        defer { exactTime.cancel() }
        try await waitUntil { content()?.aliases == [person.id: ["Tay"]] }
        let committed = try #require(content())
        let results = try await GraphFind("Tay", presentationID: committed.presentationID).matches(
            in: committed.nodes, aliases: committed.aliases
        ) {}
        #expect(results.map(\.id) == [person.id])
    }

    @Test func staleOrClearedResultsCannotReplaceSelection() async throws {
        let id = UUID()
        let request = GraphFind("Ada", presentationID: id)
        #expect(request.accepts(request, isCurrent: true, hasPreview: false))
        #expect(!request.accepts(request, isCurrent: false, hasPreview: false))
        #expect(!request.accepts(request, isCurrent: true, hasPreview: true))
        let replaced = GraphFind("Ada", presentationID: UUID())
        #expect(!request.accepts(replaced, isCurrent: true, hasPreview: false))
        let cleared = GraphFind("  ", presentationID: id)
        #expect(!request.accepts(cleared, isCurrent: true, hasPreview: false))
        #expect(!cleared.accepts(cleared, isCurrent: true, hasPreview: false))
        let results = try await cleared.matches(in: []) { Issue.record("Clearing should skip work") }
        #expect(results.isEmpty)
    }
}
