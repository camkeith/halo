import Foundation
import HaloData
import Testing

@Suite struct VaultNoteExportTests {
    @Test func keepsTheCurrentNoteAndNamedHistoryWithoutUndoBasesOrRemovedText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        _ = try await store.createFolder(name: "Work", parentID: nil, at: now)
        let folder = try #require(try await store.folders().first?.id)
        let day = try await store.createNote(
            title: "Daily", body: "retained version", runs: [TaintRun(start: 0, end: 16, label: .thirdParty)],
            folderID: folder, dailyDate: "2026-12-16", at: now)
        let original = try #require(try await store.noteVersionID(id: day))
        _ = try await store.nameNoteVersion(
            id: day, versionID: original, name: "First draft", at: now.addingTimeInterval(1))
        _ = try await store.commitNote(
            id: day, title: "Daily", body: "current", author: .owner, at: now.addingTimeInterval(2))
        let template = try await store.createNote(title: "Template", body: "template body", isTemplate: true, at: now)
        let trash = try await store.createNote(title: "Trash", body: "excluded trashed text", at: now)
        _ = try await store.trashNote(id: trash, at: now)
        let deleted = try await store.createNote(title: "Deleted", body: "excluded deleted text", at: now)
        try await store.deleteNoteNow(id: deleted)

        let first = try await store.vaultNoteExportPage(limit: 1)
        let firstID = try #require(first.last?.id)
        let notes = first + (try await store.vaultNoteExportPage(after: firstID))
        #expect(notes.map(\.id) == [day, template].sorted())
        let daily = try #require(notes.first { $0.id == day })
        #expect(daily.folderID == folder)
        #expect(daily.dailyDate == "2026-12-16")
        #expect(daily.body == "current")
        #expect(notes.first { $0.id == template }?.template == true)

        let history = try await store.vaultNoteVersionExportPage()
        #expect(history.count == 3)
        #expect(Set(history.map(\.body)) == ["retained version", "current", "template body"])
        #expect(
            notes.allSatisfy { note in history.contains { $0.id == note.currentVersionID && $0.noteID == note.id } })
        let named = try #require(history.first { $0.id == original })
        #expect(named.name == "First draft")
        #expect(named.taint.first?.label == "third-party")
        #expect(named.taint.first?.end == "retained version".utf16.count)
        try await store.removeNoteHistory(id: day)
        #expect(try await store.vaultNoteVersionExportPage().allSatisfy { $0.id != original })
    }
}
