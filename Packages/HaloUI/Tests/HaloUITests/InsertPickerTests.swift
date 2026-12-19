import Foundation
import Testing

@testable import HaloUI

/// The note's plus button (add-small-requests D3): what a row inserts, the arrow keys, and a newer read winning.
@Suite @MainActor struct InsertPickerTests {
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
        let model = InsertPickerModel { _, _ in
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
        let model = InsertPickerModel { query, kinds in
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
}
