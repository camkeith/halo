import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultOrganizationExportTests {
    @Test func keysetPagingAndLiveReferencesExcludeTrashOnlyMetadata() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.write { db in
            try db.execute(
                sql: """
                    INSERT INTO folder (id, name, name_key, created_at) VALUES ('parent', 'Parent', 'parent', 'ts');
                    INSERT INTO folder (id, parent_id, name, name_key, created_at)
                      VALUES ('child', 'parent', 'Child', 'child', 'ts');
                    INSERT INTO note (id, created_at, title, body, folder_id, trashed_at) VALUES
                      ('live', 'ts', 'Live', '', 'child', NULL), ('trash', 'ts', 'Trash', '', NULL, 'ts');
                    INSERT INTO tag (id, path, path_key, created_at) VALUES
                      ('a', 'alpha', 'alpha', 'ts'), ('b', 'beta', 'beta', 'ts'),
                      ('trash-tag', 'trashtag', 'trashtag', 'ts');
                    INSERT INTO note_tag VALUES ('live', 'a'), ('live', 'b'), ('trash', 'a'), ('trash', 'trash-tag');
                    INSERT INTO note_alias VALUES ('live', 'First', 'first'), ('live', 'Second', 'second'),
                      ('trash', 'trashalias', 'trashalias');
                    INSERT INTO property_type VALUES ('done', 'Done', 'checkbox'), ('links', 'Links', 'list'),
                      ('trash-property', 'trashproperty', 'text');
                    INSERT INTO note_property VALUES ('live', 'done'), ('live', 'links'), ('trash', 'trash-property');
                    """)
        }
        let folders = try await store.vaultFolderExportPage()
        #expect(folders.first { $0.id == "child" }?.parentID == "parent")
        #expect(try await store.vaultNoteExportPage().first?.folderID == "child")
        #expect(try await store.vaultTagExportPage().map(\.id) == ["a", "b"])
        let tag = try #require(try await store.vaultNoteTagExportPage(limit: 1).first)
        let tagTail = try await store.vaultNoteTagExportPage(after: tag.cursor)
        #expect(tag.tagID == "a")
        #expect(tagTail.map(\.tagID) == ["b"])
        #expect(tagTail.map(\.noteID) == ["live"])

        let alias = try #require(try await store.vaultNoteAliasExportPage(limit: 1).first)
        #expect(alias.alias == "First")
        #expect(try await store.vaultNoteAliasExportPage(after: alias.cursor).map(\.alias) == ["Second"])
        let aliasJSON = try JSONEncoder().encode(alias)
        #expect(!String(decoding: aliasJSON, as: UTF8.self).contains("aliasKey"))

        let types = try await store.vaultPropertyTypeExportPage()
        #expect(types.map(\.id) == ["done", "links"])
        #expect(types.map(\.type) == ["checkbox", "list"])
        let property = try #require(try await store.vaultNotePropertyExportPage(limit: 1).first)
        #expect(property.propertyTypeID == "done")
        #expect(try await store.vaultNotePropertyExportPage(after: property.cursor).map(\.propertyTypeID) == ["links"])
    }

    @Test func onlyLiveOwnerManagedPersonalizationIsProjected() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.write { db in
            try db.execute(
                sql: """
                    INSERT INTO dictionary_entry (id, term, folded, source, starred, created_at, trashed_at) VALUES
                      ('manual', 'Owner', 'owner', 'manual', 1, 'ts', NULL),
                      ('imported', 'Imported', 'imported', 'imported', 0, 'ts', NULL),
                      ('learned', 'Context entry', 'learned', 'learned', 0, 'ts', NULL),
                      ('trashed', 'Trashed entry', 'trashed', 'manual', 0, 'ts', 'ts');
                    INSERT INTO dictionary_alias (id, entry_id, text, folded, source, learned_via, last_seen_at, trashed_at)
                      VALUES ('ali-manual', 'manual', 'Owner alias', 'owner', 'manual', NULL, 'ts', NULL),
                        ('ali-imported', 'imported', 'Imported alias', 'imported', 'imported', NULL, 'ts', NULL),
                        ('ali-taught', 'manual', 'Taught alias', 'taught', 'learned', 'teach', 'ts', NULL),
                        ('ali-context', 'manual', 'Context alias', 'context', 'learned', 'field', 'ts', NULL),
                        ('ali-owner-learned', 'learned', 'Manual alias of learned', 'owner', 'manual', NULL, 'ts', NULL),
                        ('ali-owner-trashed', 'trashed', 'Alias of trash', 'trashed', 'manual', NULL, 'ts', NULL),
                        ('ali-trashed', 'manual', 'Trashed alias', 'trashed', 'manual', NULL, 'ts', 'ts');
                    INSERT INTO snippet (id, trigger_phrase, folded, expansion, created_at, updated_at, trashed_at) VALUES
                      ('live', 'Date and Paste', 'live', '{date} {clipboard}', 'ts', 'ts', NULL),
                      ('trash', 'trashed snippet', 'trash', 'deleted expansion', 'ts', 'ts', 'ts');
                    INSERT INTO learn_candidate (id, wrong_folded, wrong_text, right_text, first_seen_at, last_seen_at)
                      VALUES ('candidate', 'candidate', 'Candidate raw', 'Candidate text', 'ts', 'ts');
                    INSERT INTO vocabulary_tombstone (id, span_folded, term_folded, created_at)
                      VALUES ('tombstone', 'tombstone text', 'tombstone term', 'ts');
                    """)
        }
        let first = try #require(try await store.vaultDictionaryEntryExportPage(limit: 1).first)
        #expect(first.id == "imported")
        let entries = [first] + (try await store.vaultDictionaryEntryExportPage(after: first.id))
        #expect(entries.map(\.term) == ["Imported", "Owner"])
        #expect(entries.map(\.starred) == [false, true])
        let aliases = try await store.vaultDictionaryAliasExportPage()
        #expect(aliases.map(\.text) == ["Imported alias", "Owner alias", "Taught alias"])
        #expect(aliases.map(\.origin) == ["imported", "manual", "taught"])
        let entryIDs = Set(entries.map(\.id))
        #expect(aliases.allSatisfy { entryIDs.contains($0.entryID) })
        let snippets = try await store.vaultSnippetExportPage()
        #expect(snippets.map(\.expansion) == ["{date} {clipboard}"])

        let encoder = JSONEncoder()
        let output = try [encoder.encode(entries), encoder.encode(aliases), encoder.encode(snippets)]
            .map { String(decoding: $0, as: UTF8.self) }.joined()
        for sentinel in ["Trashed", "Context", "Candidate", "tombstone", "deleted", "folded", "lastSeen", "useCount"] {
            #expect(!output.contains(sentinel))
        }
    }
}
