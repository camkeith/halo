import Foundation
import HaloNotes
import Testing

@testable import HaloUI

/// The note's plus button (add-small-requests D3): what a row inserts, the arrow keys, and a newer read winning.
@Suite @MainActor struct InsertPickerTests {
    /// A model in the Notes segment, which lists no Blocks section, so these cases read the library rows alone.
    private static func libraryModel(
        _ load: @escaping @MainActor (String, Set<InsertItem.Kind>) async -> [InsertSection]
    ) -> InsertPickerModel {
        let model = InsertPickerModel(load: load)
        model.filter = .notes
        return model
    }

    private static func item(_ id: String, _ kind: InsertItem.Kind = .note) -> InsertItem {
        InsertItem(kind: kind, itemID: id, title: id, detail: "Dec 7 \u{00B7} 2:20 PM")
    }

    @Test func aLinkKeepsItsTitleReadable() {
        #expect(InsertItem.noteLink(title: "Q1 planning", url: "halo://note/1") == "[[Q1 planning]]")
        #expect(InsertItem.noteLink(title: "a|b", url: "halo://note/1") == "[a|b](halo://note/1)")
        #expect(InsertItem.noteLink(title: "", url: "halo://note/1") == "[Untitled](halo://note/1)")
        #expect(
            InsertItem.link(title: "Plan [draft]\nwith Jon", url: "halo://meeting/1")
                == "[Plan \\[draft\\] with Jon](halo://meeting/1)")
    }

    @Test func arrowsMoveThroughEverySectionAndStopAtTheEnds() async {
        let model = Self.libraryModel { _, _ in
            [
                InsertSection(title: "Related", items: [Self.item("a")]), InsertSection(title: "Empty", items: []),
                InsertSection(title: "Recent", items: [Self.item("b", .meeting), Self.item("c", .dictation)]),
            ]
        }
        await model.reload()
        #expect(model.sections.map(\.title) == ["Related", "Recent"])
        #expect(model.selected?.itemID == "a")
        model.moveSelection(by: -1)
        #expect(model.selected?.itemID == "a")
        for _ in 0..<4 { model.moveSelection(by: 1) }
        #expect(model.selected?.itemID == "c")
    }

    @Test func aNewSearchAsksForItsWordsAndKindsAndSelectsItsFirstRow() async {
        var asked: [(String, Set<InsertItem.Kind>)] = []
        let model = Self.libraryModel { query, kinds in
            asked.append((query, kinds))
            return [InsertSection(title: "Results", items: [Self.item(query.isEmpty ? "old" : "new")])]
        }
        await model.reload()
        model.query = "  budget "
        model.filter = .meetings
        await model.reload()
        #expect(asked.last?.0 == "budget")
        #expect(asked.last?.1 == [.meeting])
        #expect(model.selected?.itemID == "new")
    }

    /// A row of the last search that also answers this one is not selected for that: the first row is the best match.
    @Test func aNewSearchSelectsItsBestRowUnlessThePersonMoved() async {
        let model = Self.libraryModel { query, _ in
            let rows = (query.isEmpty ? [] : ["budget"]) + ["recent", "older"]
            return [InsertSection(title: "Results", items: rows.map { Self.item($0) })]
        }
        await model.reload()
        #expect(model.selected?.itemID == "recent")
        model.query = "bud"
        await model.reload()
        #expect(model.selected?.itemID == "budget")
        // Moved while this search's rows were loading, and once more before they were read again.
        model.query = "budg"
        model.moveSelection(by: 1)
        await model.reload()
        #expect(model.selected?.itemID == "recent")
        model.query = "budge"
        await model.reload()
        #expect(model.selected?.itemID == "budget")
    }

    @Test func aReturnIsDroppedWithMoreTypingOrWhenItsRowIsGone() async {
        let model = Self.libraryModel { query, _ in
            [InsertSection(title: "Results", items: (query.isEmpty ? ["a", "b"] : ["c"]).map { Self.item($0) })]
        }
        var inserted: [String] = []
        await model.reload()
        model.query = "c"
        model.choose { inserted.append($0.itemID) }
        model.query = ""
        model.query = "c"
        await model.reload()
        #expect(inserted.isEmpty)

        model.query = ""
        await model.reload()
        model.query = "c"
        model.moveSelection(by: 1)
        model.choose { inserted.append($0.itemID) }
        await model.reload()
        #expect(inserted.isEmpty)
        #expect(model.selected?.itemID == "c")
    }

    // MARK: Blocks (add-notes-live-editing D2)

    private static func withLibrary() -> InsertPickerModel {
        InsertPickerModel { query, _ in
            [InsertSection(title: "Recent", items: [Self.item(query.isEmpty ? "Roadmap" : "Table talk")])]
        }
    }

    @Test func blocksComeFirstForAnEmptyQuery() async {
        let model = Self.withLibrary()
        await model.reload()
        #expect(model.sections.map(\.title) == ["Blocks", "Recent"])
        #expect(model.sections.first?.items.compactMap(\.component) == NoteComponent.allCases)
        #expect(model.selected?.component == .bodyText)
        #expect(model.sections.first?.items.first { $0.component == .table }?.title == "Table\u{2026}")
    }

    @Test func blocksFollowTheSearchField() async {
        let model = Self.withLibrary()
        model.query = "tab"
        await model.reload()
        #expect(model.sections.map(\.title) == ["Blocks", "Recent"])
        #expect(model.sections.first?.items.compactMap(\.component) == [.table])
        model.query = "roadmap"
        await model.reload()
        #expect(model.sections.map(\.title) == ["Recent"])
    }

    @Test func noBlocksInTheOtherSegments() async {
        for filter in [InsertFilter.notes, .meetings, .dictations] {
            let model = Self.withLibrary()
            model.filter = filter
            await model.reload()
            #expect(model.sections.map(\.title) == ["Recent"], "\(filter)")
            #expect(!filter.kinds.contains(.block))
        }
        #expect(!InsertFilter.all.kinds.contains(.block))
    }

    @Test func blocksAreDisabledInReading() async {
        let model = Self.withLibrary()
        model.blocksEnabled = false
        await model.reload()
        #expect(model.sections.first?.title == "Blocks")
        var inserted: [InsertItem] = []
        model.choose { inserted.append($0) }
        #expect(inserted.isEmpty)
        #expect(!model.isEnabled(InsertItem.block(.table)))
        #expect(model.isEnabled(Self.item("Roadmap")))
        // The library rows still insert.
        for _ in 0..<NoteComponent.allCases.count { model.moveSelection(by: 1) }
        model.choose { inserted.append($0) }
        #expect(inserted.map(\.itemID) == ["Roadmap"])
    }

    @Test func returnInsertsABlock() async {
        let model = Self.withLibrary()
        model.query = "divider"
        await model.reload()
        var inserted: [InsertItem] = []
        model.choose { inserted.append($0) }
        #expect(inserted.map(\.component) == [.divider])
        #expect(inserted.first?.kind == .block)
    }

    /// Where a block cannot go, Blocks leaves it out (design D2).
    @Test func blocksFollowWhereABlockCanGo() async {
        let model = Self.withLibrary()
        model.blockRegion = .table
        await model.reload()
        #expect(
            model.sections.first?.items.compactMap(\.component) == NoteComponent.allCases.filter { $0.kind == .inline })
        model.blockRegion = .codeBlock
        model.query = "t"
        await model.reload()
        #expect(model.sections.first?.items.compactMap(\.component) == [.todaysDate, .currentTime])
    }

    /// A Blocks row inserts through the catalog at the caret.
    @Test func aBlocksRowInsertsAtTheCaret() throws {
        let harness = EditorHarness(text: "Plans")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let item = InsertItem.block(.divider)
        view.insertComponent(try #require(item.component), placement: .atCaret)
        #expect(view.string == "Plans\n\n---\n\n")
        #expect(item.spoken == "Divider, block")
    }

    /// Library rows write links or words: off in front matter and code with the first sentence of the D2 help,
    /// on in a table row. Choose Image or PDF… is a block: only in the body, with both sentences.
    @Test func whereLibraryRowsAndFilesGo() {
        let model = Self.withLibrary()
        let note = Self.item("Roadmap")
        #expect(model.isEnabled(note) && model.canChooseFile && model.help(note) == nil)
        model.blockRegion = .table
        #expect(model.isEnabled(note) && !model.canChooseFile)
        #expect(
            model.chooseFileHelp?.tooltip
                == "Move out of the table to add this. The + beside the table adds it after the table.")
        #expect(model.chooseFileHelp?.accessibility == "Move out of the table to add this.")
        for (region, place) in [(BlockEdits.Region.frontMatter, "properties"), (.codeBlock, "code block")] {
            model.blockRegion = region
            for kind in [InsertItem.Kind.note, .meeting, .dictation] {
                #expect(!model.isEnabled(Self.item("x", kind)))
            }
            #expect(model.help(note) == "Move out of the \(place) to add this.")
            #expect(!model.canChooseFile)
        }
        model.blockRegion = .body
        model.blocksEnabled = false
        #expect(!model.canChooseFile && model.isEnabled(note))
    }

    /// A library row off where the caret is inserts nothing on Return.
    @Test func returnOnARowThatIsOff() async {
        let model = Self.libraryModel { _, _ in [InsertSection(title: "Recent", items: [Self.item("Roadmap")])] }
        model.blockRegion = .frontMatter
        await model.reload()
        var inserted: [InsertItem] = []
        model.choose { inserted.append($0) }
        #expect(inserted.isEmpty)
    }
}
