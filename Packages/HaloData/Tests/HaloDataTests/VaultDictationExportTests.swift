import Foundation
import HaloData
import Testing

@Suite struct VaultDictationExportTests {
    @Test func exportsOnlyTheApprovedTranscriptFieldsFromEligibleRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let time = Date(timeIntervalSince1970: 1_800_000_000.125)
        let cleaned = try await store.insertDictation(
            rawText: "unexported raw", cleanedText: "shown cleaned", bundleID: "private.bundle", createdAt: time)
        let raw = try await store.insertDictation(
            rawText: "shown raw", cleanedText: "unexported cleanup", bundleID: nil, createdAt: time)
        try await store.setAIEditUndone(id: raw, true)
        let corrected = try await store.insertDictation(
            rawText: "unexported original", cleanedText: "unexported intermediate", bundleID: nil, createdAt: time)
        try await store.setCorrectedText(id: corrected, text: "shown correction\nwith a second line")
        let blank = try await store.insertDictation(
            rawText: "unexported removed text", cleanedText: nil, bundleID: nil, createdAt: time)
        try await store.setCorrectedText(id: blank, text: " \t\n")
        let trashed = try await store.insertDictation(
            rawText: "unexported trash", cleanedText: nil, bundleID: nil, createdAt: time)
        _ = try await store.trashDictations(ids: [trashed], at: time)
        let deleted = try await store.insertDictation(
            rawText: "unexported deleted", cleanedText: nil, bundleID: nil, createdAt: time)
        try await store.deleteDictation(id: deleted)
        _ = try await store.insertDictation(
            rawText: "unexported expired", cleanedText: nil, bundleID: nil,
            createdAt: time.addingTimeInterval(-31 * 86_400))
        try await beginJournal(store, id: UUID(), at: time)

        let first = try await store.vaultDictationExportPage(limit: 2, at: time)
        let cursor = try #require(first.last?.id)
        let second = try await store.vaultDictationExportPage(after: cursor, limit: 2, at: time)
        let end = try #require(second.last?.id)
        #expect(try await store.vaultDictationExportPage(after: end, limit: 2, at: time).isEmpty)

        let rows = first + second
        #expect(rows.map(\.id) == [cleaned, raw, corrected, blank].sorted())
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        #expect(byID[cleaned]?.text == "shown cleaned")
        #expect(byID[raw]?.text == "shown raw")
        #expect(byID[corrected]?.text == "shown correction\nwith a second line")
        #expect(byID[corrected]?.correction == byID[corrected]?.text)
        #expect(byID[cleaned]?.correction == nil)
        #expect(byID[blank]?.text == "")
        #expect(byID[blank]?.correction == "")
        #expect(rows.allSatisfy { $0.createdAt.hasSuffix(".125Z") && $0.origin == "dictation" })
        #expect(rows.allSatisfy { $0.taint == "first-party" })

        let encoded = try JSONEncoder().encode(rows)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        let allowed: Set<String> = [
            "id", "createdAt", "timeZoneOffsetMinutes", "text", "correction", "origin", "taint",
        ]
        #expect(json.allSatisfy { Set($0.keys).isSubset(of: allowed) })
        let exported = String(decoding: encoded, as: UTF8.self)
        #expect(!exported.contains("unexported"))
        #expect(!exported.contains("private.bundle"))
    }
}
