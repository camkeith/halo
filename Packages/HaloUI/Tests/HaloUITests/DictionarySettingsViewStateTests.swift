import Foundation
import HaloUI
import Testing

/// The Dictionary pane's states and strings, word for word from add-personalization design.md D15 and D16. The
/// search keys are supplied here, as the App supplies `TermFold.key` values.
@Suite struct DictionarySettingsViewStateTests {
    private typealias S = DictionarySettingsViewState

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()
    private static let now = Date(timeIntervalSince1970: 1_796_040_000)
    private static func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private static let rows: [S.Row] = [
        S.Row(id: "1", word: "Szaphir", aliases: ["Safeer"], uses: 4, searchKeys: ["szaphir", "safeer"]),
        S.Row(id: "2", word: "pgvector", uses: 9, searchKeys: ["pgvector"]),
        S.Row(
            id: "3", word: "Saphyre", aliases: ["Szaphir"], source: .imported, uses: 4,
            searchKeys: ["saphyre", "szaphir"]),
        S.Row(
            id: "4", word: "Joaquín", source: .learned, learned: S.Learned(date: daysAgo(1), path: .field),
            uses: 0, searchKeys: ["joaquin"]),
        S.Row(
            id: "5", word: "Eoin", aliases: ["Owen"],
            learned: S.Learned(date: now.addingTimeInterval(-60), path: .teach),
            uses: 1, searchKeys: ["eoin", "owen"]),
        S.Row(
            id: "6", word: "Mairéad", aliases: ["Marid"], source: .learned,
            learned: S.Learned(date: now.addingTimeInterval(-3_600), path: .correction), uses: 2,
            searchKeys: ["mairead", "marid"]),
    ]

    private func state(_ change: (inout S) -> Void = { _ in }) -> S {
        var state = S(rows: Self.rows, boosting: .ready, now: Self.now, calendar: Self.calendar)
        change(&state)
        return state
    }

    @Test func headerAndTableStrings() {
        #expect(S.headerLine == "Halo spells these words your way, on this Mac.")
        #expect(S.starHint == "Starred words are listened for first.")
        #expect(S.clearLearnedTitle == "Clear Learned Words…")
        #expect(S.deleteAllTitle == "Delete All Words…")
        #expect(S.importTitle == "Import…")
        #expect(S.Filter.allCases.map(\.title) == ["All", "Learned"])
        #expect(
            [S.wordTitle, S.soundsLikeTitle, S.addedTitle, S.usedTitle] == ["Word", "Sounds like", "Added", "Used"])
    }

    @Test func allSortsByUseThenWord() {
        let state = state()
        #expect(state.visibleRows.map(\.word) == ["pgvector", "Saphyre", "Szaphir", "Mairéad", "Eoin", "Joaquín"])
        #expect(state.visibleSuggestions.isEmpty)
        #expect(state.addedText(Self.rows[0]) == "Added by you")
        #expect(state.addedText(Self.rows[2]) == "Imported")
        #expect(state.addedText(Self.rows[3]) == "Learned")
        #expect(Self.rows[0].soundsLike == "Safeer")
    }

    @Test func searchMatchesTheWordAndTheAliasesByKey() {
        let found = state {
            $0.search = "Sza"
            $0.searchKey = "sza"
        }.visibleRows
        #expect(Set(found.map(\.word)) == ["Szaphir", "Saphyre"])
        let none = state { $0.searchKey = "zzz" }.visibleRows
        #expect(none.isEmpty)
    }

    @Test func learnedShowsSuggestionsFirstThenLearnedRowsNewestFirst() {
        let state = state {
            $0.filter = .learned
            $0.suggestions = [
                S.Suggestion(id: "c1", wrong: "Safeer", right: "Szaphir", searchKeys: ["safeer", "szaphir"]),
                S.Suggestion(
                    id: "c2", wrong: "Cubectl", right: "kubectl", count: 2, searchKeys: ["cubectl", "kubectl"]),
            ]
        }
        #expect(
            state.visibleSuggestions.map(\.title) == ["Safeer → Szaphir, seen once", "Cubectl → kubectl, seen 2 times"])
        #expect(state.visibleRows.map(\.word) == ["Eoin", "Mairéad", "Joaquín"])
        #expect(state.addedText(Self.rows[5]) == "Today, from a correction")
        #expect(state.addedText(Self.rows[3]) == "Yesterday, from the same field")
        #expect(state.addedText(Self.rows[4]) == "From Teach Halo")
        var older = Self.rows[5]
        older.learned = S.Learned(date: Self.daysAgo(10), path: .correction)
        #expect(state.addedText(older) == "Nov 20, 2026, from a correction")
    }

    @Test func duplicateAndCommonAliasLines() {
        let duplicate = state { $0.duplicate = Self.rows[1] }
        #expect(duplicate.duplicateMessage == "Already in your dictionary as “pgvector”.")
        #expect(state().duplicateMessage == nil)
        let sql = S.Row(
            id: "7", word: "SQL", aliases: ["sequel"], searchKeys: ["sql", "sequel"], commonAlias: "sequel")
        #expect(sql.commonAliasNote == "Halo will write “SQL” every time you say “sequel”.")
        #expect(Self.rows[0].commonAliasNote == nil)
    }

    @Test func boostingFooterForEveryState() {
        let lines: [(S.Boosting, String, S.BoostingAction?)] = [
            (
                .missing,
                "Halo can also listen for these words while it transcribes, with a 103 MB model from Hugging Face. "
                    + "Downloading leaves this Mac.", .download
            ),
            (.downloading(percent: 42), "Downloading from Hugging Face.", .cancel),
            (.checking, "Checking the download.", nil),
            (
                .downloadFailed(.offline),
                "Halo is Offline. Turn off Offline in Settings > Privacy to download."
                    + " Downloading again from Hugging Face leaves this Mac.",
                .downloadAgain
            ),
            (
                .downloadFailed(.integrity),
                "The download did not pass its check. Downloading again from Hugging Face leaves this Mac.",
                .downloadAgain
            ),
            (
                .downloadFailed(.network),
                "Halo couldn't reach Hugging Face. Downloading again from Hugging Face leaves this Mac.",
                .downloadAgain
            ),
            (
                .downloadFailed(.space),
                "This Mac doesn't have room for the 103 MB model. Downloading again from Hugging Face leaves this Mac.",
                .downloadAgain
            ),
            (
                .downloadFailed(.fileSystem),
                "Halo couldn't save the download. Downloading again from Hugging Face leaves this Mac.",
                .downloadAgain
            ),
            (.starting, "Starting on this Mac.", nil),
            (.ready, "Listens for up to 50 of these words in English dictation.", nil),
            (.serviceFailed, "Word boosting could not start. Spelling still applies.", nil),
        ]
        for (boosting, line, action) in lines {
            let state = state { $0.boosting = boosting }
            #expect(state.showsFooter)
            #expect(state.boostingLine == line)
            #expect(state.boostingAction == action)
        }
        #expect(S.BoostingAction.download.title == "Download")
        #expect(S.BoostingAction.downloadAgain.title == "Download again")
        #expect(S.BoostingAction.cancel.title == "Cancel")
        #expect(state { $0.boosting = .downloading(percent: 42) }.boostingProgress == 0.42)
        #expect(state { $0.boosting = .downloading(percent: 42) }.boostingPercentText == "42%")
        #expect(state { $0.boosting = .ready }.boostingProgress == nil)
    }

    @Test func emptyDictionaryHidesTheFooterAndShowsTheEmptyState() {
        let empty = S(rows: [], boosting: .missing)
        #expect(empty.isEmpty)
        #expect(!empty.showsFooter)
        #expect(S.emptyTitle == "Teach Halo your words.")
        #expect(S.emptySentence == "Halo spells the names and terms you add here, in every app.")
        #expect(S.addTitle == "Add Word")
        #expect(
            S.emptyFootnote == "You can also select a word in any app and choose Services › Add to Halo Dictionary.")
        // A suggestion alone is not empty: Learned lists it.
        #expect(!S(suggestions: [S.Suggestion(id: "c", wrong: "a", right: "b")]).isEmpty)
    }

    @Test func importSummaries() {
        let words = ImportSummary(kind: .words, adding: 212, duplicates: 3, tooLong: 1)
        #expect(words.title == "Import 212 words.")
        #expect(words.message == "3 are already in your dictionary; 1 is longer than 60 characters.")
        let over = ImportSummary(kind: .words, adding: 1_000, overLimit: 500)
        #expect(over.title == "Import 1,000 words.")
        #expect(
            over.message
                == "Halo imports up to 1,000 at a time. 500 rows were left out; import the file again to add them.")
        let nothing = ImportSummary(kind: .snippets, adding: 0, duplicates: 1)
        #expect(nothing.title == "Nothing new to import.")
        #expect(nothing.message == "1 is already in your snippets.")
        #expect(!nothing.canImport)
        #expect(ImportSummary(kind: .snippets, adding: 1).title == "Import 1 snippet.")
        // QA personalize-5: "sounds like" rows are counted as spellings, not as new words.
        let spellings = ImportSummary(kind: .words, adding: 2, spellings: 1)
        #expect(spellings.title == "Import 2 words and 1 sounds-like spelling.")
        let onlySpellings = ImportSummary(kind: .words, adding: 0, spellings: 2)
        #expect(onlySpellings.title == "Import 2 sounds-like spellings.")
        #expect(onlySpellings.canImport)
        // QA personalize-4: typed shortcuts are left out and the sheet says why.
        let typed = ImportSummary(kind: .snippets, adding: 1, duplicates: 1, typedShortcuts: 2)
        #expect(
            typed.message
                == "1 is already in your snippets; 2 are typed shortcuts that start or end with punctuation. "
                + "Halo hears words, not punctuation, so they would expand ordinary speech.")
        #expect(
            ImportSummary(kind: .snippets, adding: 0, typedShortcuts: 1).message
                == "1 is a typed shortcut that starts or ends with punctuation. "
                + "Halo hears words, not punctuation, so it would expand ordinary speech.")
    }

    @Test func voiceOverLabel() {
        var row = Self.rows[0]
        row.starred = true
        #expect(state().accessibilityLabel(row) == "Szaphir, starred, sounds like Safeer, Added by you, used 4 times")
    }

    /// A locked library, a search with no match and an empty Learned filter each say so instead of a bare table.
    @Test func contentForLockedNoMatchesAndLearnedEmpty() {
        #expect(state { $0.locked = true }.content == .locked)
        #expect(!state { $0.locked = true }.showsFooter)
        #expect(S(locked: false).content == .empty)
        let none = state {
            $0.search = "zzz"
            $0.searchKey = "zzz"
        }
        #expect(none.content == .noMatches)
        #expect(none.noMatchesTitle == "No words match \u{201C}zzz\u{201D}.")
        let learned = state {
            $0.rows = $0.rows.map { row in
                var row = row
                row.learned = nil
                return row
            }
            $0.suggestions = []
            $0.filter = .learned
        }
        #expect(learned.content == .learnedEmpty)
        #expect(state { _ in }.content == .table)
        let suggestion = S.Suggestion(id: "s", wrong: "Cubectl", right: "kubectl")
        #expect(S.addSuggestionLabel(suggestion) == "Add kubectl for Cubectl")
        #expect(S.dismissSuggestionLabel(suggestion) == "Dismiss Cubectl \u{2192} kubectl")
    }

    /// A first sighting writes a suggestion and no entry: All points to Learned instead of "No words match “”.",
    /// and Learned shows the suggestion with no learned row.
    @Test func suggestionsOnlyPointToLearned() {
        let suggestion = S.Suggestion(id: "s", wrong: "Cubectl", right: "kubectl")
        var only = S(suggestions: [suggestion], boosting: .ready, now: Self.now, calendar: Self.calendar)
        #expect(!only.isEmpty)
        #expect(only.content == .suggestionsWaiting)
        #expect(only.suggestionsWaitingTitle == "Halo has a suggestion for you.")
        #expect(
            S.suggestionsWaitingSentence
                == "Halo saw you fix a word once. Add it to your dictionary or dismiss it under Learned.")
        #expect(S.showSuggestionsTitle == "Show Suggestions")
        only.suggestions.append(S.Suggestion(id: "t", wrong: "Safeer", right: "Szaphir"))
        #expect(only.suggestionsWaitingTitle == "Halo has 2 suggestions for you.")
        only.search = "zzz"
        only.searchKey = "zzz"
        #expect(only.content == .noMatches)
        only.search = ""
        only.searchKey = ""
        only.filter = .learned
        #expect(only.content == .table)
        #expect(only.visibleRows.isEmpty)
        #expect(only.visibleSuggestions.count == 2)
    }
}
