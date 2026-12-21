import Foundation
import Testing

@testable import HaloData

/// The owner's editor save keeps the labels the editor sends, raised on the lines it left whole
/// (`TaintRuns.editorStored`): it never fails for a label and never lowers a line it did not change.
@Suite struct EditorSaveTaintTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    private func withNote(
        _ body: String, runs: [TaintRun], _ test: (LocalStore, String) async throws -> Void
    ) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "List", body: body, runs: runs, at: time)
        try await test(store, note)
    }

    @discardableResult
    private func save(
        _ store: LocalStore, _ note: String, _ body: String, _ runs: [TaintRun]?, author: ChangeAuthor = .owner
    ) async throws -> NoteBase {
        let base = NoteBase(
            versionID: try await store.noteVersionID(id: note), title: try await store.noteRecord(id: note)?.title)
        return try await store.saveNote(id: note, base: base, body: body, runs: runs, author: author, at: time + 60)
    }

    /// A pasted list line deleted beside a list line the owner typed: the editor sends no labels. The character
    /// matcher would pair the deleted line's "- B" with "- Bread" and refuse the save as lowering a label.
    @Test(arguments: ["- Buy milk", "- [ ] Buy milk", "Buy milk", "Call Jon"])
    func deletingAPastedLineBesideATypedLineSaves(_ pasted: String) async throws {
        let body = "- Eggs\n\(pasted)\n- Bread"
        let start = "- Eggs\n".utf16.count
        let runs = [TaintRun(start: start, end: start + pasted.utf16.count, label: .thirdParty)]
        try await withNote(body, runs: runs) { store, note in
            try await save(store, note, "- Eggs\n- Bread", [])
            #expect(try await store.noteBody(id: note) == "- Eggs\n- Bread")
            #expect(try await store.noteTaintRuns(id: note) == [])
        }
    }

    /// Letters typed over part of a pasted line are the owner's, as the editor sends them; the rest of the line keeps
    /// its label.
    @Test func typedLettersInAChangedLineAreTheOwners() async throws {
        let body = "Own\nTide at 9am today"
        let runs = [TaintRun(start: 4, end: 19, label: .thirdParty)]
        try await withNote(body, runs: runs) { store, note in
            try await save(
                store, note, "Own\nTide at 10am today",
                [TaintRun(start: 4, end: 12, label: .thirdParty), TaintRun(start: 16, end: 20, label: .thirdParty)])
            #expect(
                try await store.noteTaintRuns(id: note) == [
                    TaintRun(start: 4, end: 12, label: .thirdParty), TaintRun(start: 16, end: 20, label: .thirdParty),
                ])
        }
    }

    /// An editor save that sends no labels for a line it left whole does not clear that line: Mark as My Writing
    /// does that. A last line that only gained a line break is the same line.
    @Test func aLineTheSaveLeftWholeKeepsItsLabel() async throws {
        let body = "Clipped line\nOwn"
        let runs = [TaintRun(start: 0, end: 12, label: .thirdParty)]
        try await withNote(body, runs: runs) { store, note in
            try await save(store, note, "Clipped line\nOwn\nMore", [])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 0, end: 12, label: .thirdParty)])
        }
        try await withNote("Own\nClipped line", runs: [TaintRun(start: 4, end: 16, label: .thirdParty)]) {
            store, note in
            try await save(store, note, "Own\nClipped line\nMore", [])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 4, end: 16, label: .thirdParty)])
        }
    }

    /// A label the editor raises is kept.
    @Test func aLabelTheEditorRaisesIsKept() async throws {
        try await withNote("Own\nMore", runs: []) { store, note in
            try await save(store, note, "Own\nMore\nPasted", [TaintRun(start: 9, end: 15, label: .thirdParty)])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 9, end: 15, label: .thirdParty)])
        }
    }

    /// Runs that do not fit the text fail the save and write nothing.
    @Test func runsPastTheEndWriteNothing() async throws {
        try await withNote("Own", runs: []) { store, note in
            let version = try await store.noteVersionID(id: note)
            await #expect(throws: StoreError.invalidJournal) {
                try await save(store, note, "Own!", [TaintRun(start: 2, end: 9, label: .thirdParty)])
            }
            #expect(try await store.noteVersionID(id: note) == version)
            #expect(try await store.noteBody(id: note) == "Own")
        }
    }

    /// Another author's save, and an owner's save without runs, label by the diff as before: an agent cannot clear
    /// taint through `saveNote`.
    @Test func otherSavesKeepTheDiffRules() async throws {
        let body = "Clipped line"
        let runs = [TaintRun(start: 0, end: 12, label: .thirdParty)]
        try await withNote(body, runs: runs) { store, note in
            await #expect(throws: StoreError.invalidJournal) {
                try await save(store, note, "Clipped line!", [], author: .agent)
            }
            try await save(store, note, "Clipped line!", nil)
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 0, end: 12, label: .thirdParty)])
        }
    }

    private func lastSet(_ store: LocalStore) async throws -> String {
        try await store.withDatabase { db in
            try #require(try String.fetchOne(db, sql: "SELECT id FROM change_set ORDER BY seq DESC LIMIT 1"))
        }
    }

    /// An outside paste stays third-party while the owner types around it, moves it, cuts and pastes it back, and
    /// undoes the last save: each save sends the paste's label with it, and Undo restores the earlier version's.
    @Test func anOutsidePasteStaysThirdPartyThroughEdits() async throws {
        try await withNote("Own", runs: []) { store, note in
            try await save(store, note, "Own\nTide 9am", [TaintRun(start: 4, end: 12, label: .thirdParty)])
            try await save(store, note, "Note: Own\nTide 9am!", [TaintRun(start: 10, end: 18, label: .thirdParty)])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 10, end: 18, label: .thirdParty)])
            try await save(store, note, "Tide 9am\nNote: Own\n!", [TaintRun(start: 0, end: 8, label: .thirdParty)])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 0, end: 8, label: .thirdParty)])
            try await save(store, note, "Note: Own\n!\nTide 9am", [TaintRun(start: 12, end: 20, label: .thirdParty)])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 12, end: 20, label: .thirdParty)])
            _ = try await store.undoChangeSet(id: try await lastSet(store), at: time + 120)
            #expect(try await store.noteBody(id: note) == "Tide 9am\nNote: Own\n!")
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 0, end: 8, label: .thirdParty)])
        }
    }

    /// Halo's line keeps its label through owner saves elsewhere; letters the owner retypes in it are the owner's;
    /// and a save whose map drops Halo's label on a line it left whole is carried, not refused: the line keeps it.
    @Test func halosLabelsStayUnlessTheOwnerRetypesThem() async throws {
        try await withNote("Own", runs: []) { store, note in
            _ = try await store.commitNote(
                id: note, title: "List", body: "Own\nHalo line", author: .agent,
                runs: [TaintRun(start: 4, end: 13, label: .mixed)], at: time + 30)
            try await save(store, note, "Own!\nHalo line", [TaintRun(start: 5, end: 14, label: .mixed)])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 5, end: 14, label: .mixed)])
            try await save(store, note, "Own!\nHalo LINE", [TaintRun(start: 5, end: 10, label: .mixed)])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 5, end: 10, label: .mixed)])
            try await save(store, note, "Own!!\nHalo LINE", [])
            #expect(try await store.noteTaintRuns(id: note) == [TaintRun(start: 6, end: 11, label: .mixed)])
        }
    }
}
