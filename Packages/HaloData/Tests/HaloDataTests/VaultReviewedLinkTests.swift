import Foundation
import Testing

@testable import HaloData

@Suite struct VaultReviewedLinkTests {
    @Test func currentDecisionsBindExactBytesAndNeverAdoptAnUnrelatedTitle() async throws {
        let files = StoreFixture()
        defer { files.remove() }
        let store = files.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        try await store.beginVaultImport(sourceID: "review", at: time)
        let body = "é [[Target#Heading]] [[Missing]]"
        let range = (body as NSString).range(of: "[[Target#Heading]]")
        let missing = (body as NSString).range(of: "[[Missing]]")
        let source = VaultImportNote(
            sourceID: "review", entryID: "source", noteID: "source", title: "Source", body: body, folders: [],
            clipping: false,
            occurrences: [
                .init(targetRange: NSRange(location: range.location + 2, length: 6), targetNoteID: "exact")
            ])
        let target = VaultImportNote(
            sourceID: "review", entryID: "target", noteID: "exact", title: "Renamed target", body: "# Heading",
            folders: [], clipping: false, occurrences: [])
        try await store.importVaultNote(source, at: time)
        let pending = try #require(try await store.vaultReviewedLinks(noteID: "source", matching: body))
        #expect(pending.occurrences[range] == .unresolved)
        try await store.importVaultNote(target, at: time)
        _ = try await store.createNote(title: "Target", at: time)
        _ = try await store.createNote(title: "Missing", at: time)
        let reviewed = try #require(try await store.vaultReviewedLinks(noteID: "source", matching: body))
        #expect(reviewed.isImported)
        #expect(reviewed.occurrences[range] == .note("exact"))
        #expect(reviewed.occurrences[missing] == .unresolved)
        #expect(
            try await store.vaultReviewedLinks(noteID: "source", matching: body.decomposedStringWithCanonicalMapping)
                == nil)
        let edited = body + " [[New note]]"
        _ = try await store.commitNote(id: "source", title: "Source", body: edited, author: .owner, at: time)
        #expect(try await store.vaultReviewedLinks(noteID: "source", matching: body) == nil)
        let next = try #require(try await store.vaultReviewedLinks(noteID: "source", matching: edited))
        #expect(next.occurrences[(edited as NSString).range(of: "[[New note]]")] == nil)
        #expect(next.occurrences[range] == .note("exact"))
        _ = try await store.trashNote(id: "exact", at: time)
        #expect(
            try await store.vaultReviewedLinks(noteID: "source", matching: edited)?.occurrences[range] == .unresolved)
        try await store.deleteNoteNow(id: "exact")
        #expect(
            try await store.vaultReviewedLinks(noteID: "source", matching: edited)?.occurrences[range] == .unresolved)
        let native = try await store.createNote(title: "Native", body: "[[Target]]", at: time)
        let nativeLinks = try #require(try await store.vaultReviewedLinks(noteID: native, matching: "[[Target]]"))
        #expect(!nativeLinks.isImported)
        #expect(nativeLinks.occurrences.isEmpty)
    }

    /// D4's rule across the import door: the first note to use a property name sets its library-wide type, and a
    /// later import that writes another type for the same name keeps its own row without retyping the library.
    @Test func anImportedPropertyTypeClashLeavesTheLibraryTypeAlone() async throws {
        try await withIndexedStore { store, _ in
            let time = try storeInstant("2026-03-01T10:00:00Z")
            let native = try await store.createNote(
                title: "Owner note", body: "---\ndue: 2026-03-01\nowner: Cameron\n---\nbody\n", at: time)
            #expect(
                try await store.propertyTypes().map { ($0.nameKey, $0.type) }.sorted { $0.0 < $1.0 }.map(\.1) == [
                    .date, .text,
                ])

            try await store.beginVaultImport(sourceID: "clash", at: time)
            let imported = VaultImportNote(
                sourceID: "clash", entryID: "entry", noteID: "imported", title: "Imported",
                body: "---\ndue: next week\nnote: 7\n---\nbody\n", folders: [], clipping: false, occurrences: [])
            try await store.importVaultNote(imported, at: time)
            try await store.finishVaultImport(sourceID: "clash")

            let types = Dictionary(
                uniqueKeysWithValues: try await store.propertyTypes().map { ($0.nameKey, $0.type) })
            #expect(types["due"] == .date)
            #expect(types["note"] == .number)
            #expect(types["owner"] == .text)
            // Both notes still carry the clashing name, and the export reports the library type once.
            let memberships = try await store.vaultNotePropertyExportPage()
            #expect(
                memberships.filter { $0.propertyTypeID == "due" }.map(\.noteID).sorted()
                    == ["imported", native].sorted())
            #expect(try await store.vaultPropertyTypeExportPage().filter { $0.id == "due" }.map(\.type) == ["date"])

            // Removing the note that set the type leaves the imported use and its original type.
            try await store.deleteNoteNow(id: native)
            #expect(try await store.propertyTypes().first { $0.nameKey == "due" }?.type == .date)
            try await store.deleteNoteNow(id: "imported")
            #expect(try await store.propertyTypes().contains { $0.nameKey == "due" } == false)
        }
    }
}
