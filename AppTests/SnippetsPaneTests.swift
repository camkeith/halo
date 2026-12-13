import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// The Snippets pane's model over a temporary library (add-personalization task 8.4): add, edit, remove and import
/// are each one change set that one Undo reverses; the sheet's duplicate check uses the store's key; the preview
/// fills `{date}` and names the clipboard instead of reading it.
@Suite(.serialized) @MainActor struct SnippetsPaneTests {
    private static let date = Date(timeIntervalSince1970: 1_796_040_000)

    @MainActor private struct Rig {
        let library: TemporaryStore
        let model: SnippetsPaneModel
        let undo: UndoManager

        func snippets() async throws -> [SnippetRecord] { try await library.store.snippets() }

        func undoLast() async {
            undo.undo()
            await model.undoWork?.value
        }
    }

    private func rig() async throws -> Rig {
        let library = try await TemporaryStore()
        let store = PersonalizationStore(
            backend: library.store,
            hooks: PersonalizationStore.Hooks(publish: { _ in }, prepareBoosting: { _ in }, log: { _ in }))
        let model = SnippetsPaneModel(
            environment: SnippetsPaneModel.Environment(store: { store }, chooseFile: { nil }, now: { Self.date }))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        await model.reload()
        return Rig(library: library, model: model, undo: undo)
    }

    @Test func addEditAndRemoveEachUndo() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        #expect(rig.model.state.isEmpty)

        var editor = rig.model.editor(nil)
        editor.trigger = "my address"
        editor.expansion = "1 Harbour Street\nDublin"
        #expect(editor.canSave)
        #expect(await rig.model.save(editor))
        #expect(rig.undo.undoActionName == "Add Snippet")
        let row = try #require(rig.model.state.rows.first)
        #expect(row.firstLine == "1 Harbour Street \u{2026}")

        var edit = rig.model.editor(row.id)
        #expect(edit.trigger == "my address")
        #expect(edit.title == "Edit Snippet")
        // Its own trigger is not a duplicate of itself.
        #expect(edit.triggerMessage == nil)
        edit.expansion = "2 Harbour Street"
        #expect(await rig.model.save(edit))
        #expect(rig.undo.undoActionName == "Edit Snippet")
        #expect(try await rig.snippets().first?.expansion == "2 Harbour Street")
        await rig.undoLast()
        #expect(try await rig.snippets().first?.expansion == "1 Harbour Street\nDublin")

        await rig.model.remove([row.id])
        #expect(rig.undo.undoActionName == "Remove Snippet")
        #expect(try await rig.snippets().isEmpty)
        await rig.undoLast()
        #expect(try await rig.snippets().map(\.trigger) == ["my address"])
        #expect(rig.model.state.rows.map(\.trigger) == ["my address"])
    }

    @Test func theSheetAndTheStoreAgreeOnDuplicates() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        _ = try await rig.library.store.addSnippet(trigger: "my address", expansion: "1 Harbour Street")
        await rig.model.reload()

        var editor = rig.model.editor(nil)
        editor.trigger = "My Address"
        editor.expansion = "Elsewhere"
        #expect(editor.triggerMessage == "Another snippet uses this phrase.")
        #expect(!editor.canSave)
        await #expect(throws: StoreError.self) {
            _ = try await rig.library.store.addSnippet(trigger: "My Address", expansion: "Elsewhere")
        }
        // The key the sheet uses is the store's.
        #expect(editor.triggerKey("My Address") == SnippetFold.key("my address"))
    }

    @Test func importIncludingTextReplacementsIsOneUndo() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [["shortcut": "omw", "phrase": "On my way!"]], format: .xml, options: 0)
        let url = rig.library.support.appending(path: "Text Substitutions.plist")
        try plist.write(to: url)
        rig.model.importFile(at: url)
        let summary = try #require(rig.model.state.pendingImport)
        #expect(summary.title == "Import 1 snippet.")
        #expect(try await rig.snippets().isEmpty)

        await rig.model.confirmImport()
        #expect(rig.undo.undoActionName == "Import Snippets")
        let snippets = try await rig.snippets()
        #expect(snippets.map(\.trigger) == ["omw"])
        #expect(snippets.map(\.expansion) == ["On my way!"])
        await rig.undoLast()
        #expect(try await rig.snippets().isEmpty)
    }

    @Test func anOversizedFileSaysWhyAndWritesNothing() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        let url = rig.library.support.appending(path: "snippets.txt")
        try Data(count: VocabularyImport.maximumBytes + 1).write(to: url)

        rig.model.importFile(at: url)
        #expect(rig.model.state.importRefusal == "Halo imports files up to 3 MB.")
        #expect(rig.model.state.pendingImport == nil)
        await rig.model.confirmImport()
        #expect(try await rig.snippets().isEmpty)
        #expect(!rig.undo.canUndo)
    }

    @Test func thePreviewFillsTheDateAndNamesTheClipboard() async throws {
        let rig = try await rig()
        defer { rig.library.remove() }
        var editor = rig.model.editor(nil)
        editor.trigger = "booked"
        editor.expansion = "Booked for {date}. {clipboard}"
        let line = try #require(editor.previewLine)
        #expect(line.hasPrefix("Today it would type: Booked for "))
        #expect(line.hasSuffix(". (your clipboard)"))
        #expect(!line.contains("{"))
        // 12:00 UTC on 30 November 2026 is the 30th in every time zone a test Mac uses.
        #expect(
            SnippetsPaneModel.preview("{date}", date: Self.date, locale: Locale(identifier: "en_US")) == "Nov 30, 2026")
        #expect(SnippetsPaneModel.preview("{clipboard}", date: Self.date) == "(your clipboard)")
    }
}
