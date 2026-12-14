import Foundation
import HaloUI
import Testing

/// The Snippets pane and its edit sheet, word for word from add-personalization design.md D16. The trigger key and
/// the preview are closures here, as the App passes `SnippetFold.key` and `SnippetExpander`.
@Suite struct SnippetsSettingsViewStateTests {
    private typealias S = SnippetsSettingsViewState
    private typealias E = SnippetEditorState

    private static let key: @Sendable (String) -> String = {
        $0.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
    }

    private func editor(trigger: String = "", expansion: String = "", taken: Set<String> = []) -> E {
        E(
            trigger: trigger, expansion: expansion, takenKeys: taken, triggerKey: Self.key,
            preview: { "previewed: \($0)" })
    }

    @Test func paneStrings() {
        #expect(S.headerLine == "Say a phrase, and Halo types the text you saved.")
        #expect(S.emptyTitle == "Say it once, type it always.")
        #expect(
            S.emptySentence
                == "Save text you type often, like an address or a link, and say a short phrase to insert it.")
        #expect(S.addTitle == "Add Snippet")
        #expect(
            S.footnote
                == "Snippets work in every app and language. In terminals they're pasted on one line and never run.")
        #expect([S.triggerTitle, S.expansionTitle, S.usedTitle] == ["Trigger", "Expansion", "Used"])
        #expect(S().isEmpty)
    }

    @Test func rowsShowTheFirstLineAndSortByUse() {
        let state = S(rows: [
            S.Row(
                id: "1", trigger: "my address", expansion: "1 Infinite Loop\nCupertino", uses: 2,
                searchKeys: ["my address", "1 infinite loop cupertino"]),
            S.Row(
                id: "2", trigger: "calendar link", expansion: "calendly.com/call/30-mins", uses: 7,
                searchKeys: ["calendar link"]),
        ])
        #expect(state.visibleRows.map(\.trigger) == ["calendar link", "my address"])
        #expect(state.visibleRows[1].firstLine == "1 Infinite Loop \u{2026}")
        var searched = state
        searched.searchKey = "cuper"
        #expect(searched.visibleRows.map(\.id) == ["1"])
    }

    /// The Expansion column cuts only at word boundaries, longest first (the owner's no-truncation rule).
    @Test func expansionCutsEndAtWords() {
        let row = S.Row(id: "1", trigger: "my address", expansion: "1 Infinite  Loop\nCupertino")
        #expect(row.expansionCuts == ["1 Infinite  Loop \u{2026}", "1 Infinite\u{2026}", "1\u{2026}"])
        let one = S.Row(id: "2", trigger: "link", expansion: "calendly.com/call/30-mins")
        #expect(one.expansionCuts == ["calendly.com/call/30-mins"])
        let long = S.Row(id: "3", trigger: "long", expansion: String(repeating: "word ", count: 100))
        #expect(long.expansionCuts.dropFirst().allSatisfy { $0.count <= 241 && $0.hasSuffix("word\u{2026}") })
    }

    @Test func duplicateTriggerUsesTheKeyClosure() {
        let duplicate = editor(trigger: "My Address!", expansion: "x", taken: ["my address"])
        #expect(duplicate.triggerMessage == "Another snippet uses this phrase.")
        #expect(!duplicate.canSave)
        let fresh = editor(trigger: "Home address", expansion: "x", taken: ["my address"])
        #expect(fresh.triggerMessage == nil)
        #expect(fresh.canSave)
        #expect(editor(trigger: "!!", expansion: "x").triggerMessage == "A trigger needs at least one letter or digit.")
        // QA personalize-4: a typed shortcut's punctuation is not spoken, so ";email" would fire on every "email".
        for typed in [";email", "@thanks", "addr;", "C++"] {
            let shortcut = editor(trigger: typed, expansion: "x")
            #expect(
                shortcut.triggerMessage
                    == "A trigger can't start or end with punctuation. Halo hears words, not punctuation.")
            #expect(!shortcut.canSave)
        }
        #expect(
            editor(trigger: String(repeating: "a", count: 61), expansion: "x").triggerMessage
                == "A trigger can be up to 60 characters.")
        #expect(!editor(trigger: "", expansion: "x").canSave)
        #expect(editor(trigger: "", expansion: "x").triggerMessage == nil)
    }

    @Test func overflowPastFourThousandDisablesSave() {
        let full = editor(trigger: "long", expansion: String(repeating: "a", count: 4_000))
        #expect(full.countText == "4,000 / 4,000")
        #expect(full.canSave)
        #expect(full.overflowMessage == nil)
        let over = editor(trigger: "long", expansion: String(repeating: "a", count: 4_001))
        #expect(over.countText == "4,001 / 4,000")
        #expect(over.expansionTooLong)
        #expect(over.overflowMessage == "1 character over the limit.")
        #expect(!over.canSave)
    }

    @Test func previewIsWhatTheClosureReturns() {
        let state = editor(trigger: "booked", expansion: "Booked for {date}")
        #expect(state.previewLine == "Today it would type: previewed: Booked for {date}")
        #expect(editor(trigger: "booked").previewLine == nil)
        #expect(E.Variable.allCases.map(\.title) == ["Date", "Time", "Clipboard"])
        #expect(E.Variable.allCases.map(\.token) == ["{date}", "{time}", "{clipboard}"])
        #expect(state.title == "New Snippet")
        var edit = state
        edit.id = "1"
        #expect(edit.title == "Edit Snippet")
    }

    /// A locked library and a search with no match each say so instead of a bare table.
    @Test func contentForLockedAndNoMatches() {
        let rows = [SnippetsSettingsViewState.Row(id: "a", trigger: "my address", expansion: "1 Main St")]
        #expect(SnippetsSettingsViewState(rows: rows, locked: true).content == .locked)
        #expect(SnippetsSettingsViewState().content == .empty)
        let none = SnippetsSettingsViewState(rows: rows, search: "zip", searchKey: "zip")
        #expect(none.content == .noMatches)
        #expect(none.noMatchesTitle == "No snippets match \u{201C}zip\u{201D}.")
        #expect(SnippetsSettingsViewState(rows: rows).content == .table)
    }
}
