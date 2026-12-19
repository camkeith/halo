import Foundation
import Testing

@testable import HaloUI

@Suite struct LibraryViewStateTests {
    private let zone = TimeZone(secondsFromGMT: 0)!
    private let older = Date(timeIntervalSince1970: 1_700_000_000)
    private let newer = Date(timeIntervalSince1970: 1_700_000_300)
    /// Every kind visible, as a later build with Notes and Meetings shipped.
    private let allKinds = LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations])

    @Test func homeIsEmptyOnlyWhenAllVisibleCountsAreZero() {
        #expect(isEmpty(state(.home, .empty, allKinds)))
        let meetings = LibrarySnapshot(meetings: [item("m", "Standup", older)])
        #expect(!isEmpty(state(.home, meetings, allKinds)))
        let notes = LibrarySnapshot(notes: [item("n", "Shopping", older)])
        #expect(!isEmpty(state(.home, notes, allKinds)))
        let dictations = LibrarySnapshot(dictations: [item("d", "Dictation", older)])
        #expect(!isEmpty(state(.home, dictations, allKinds)))
    }

    @Test func hiddenKindsDoNotFillHome() {
        let hidden = LibrarySnapshot(meetings: [item("m", "Standup", older)], notes: [item("n", "Shopping", older)])
        let home = state(.home, hidden, LibraryTestSupport.dictationsOnly)
        #expect(isEmpty(home))
        #expect(rows(home).isEmpty)
    }

    @Test func eachSectionIsEmptyOnItsOwnCount() {
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", older)],
            notes: [],
            dictations: [item("d", "Dictation", newer)]
        )
        #expect(!isEmpty(state(.meetings, snapshot, allKinds)))
        #expect(isEmpty(state(.notes, snapshot, allKinds)))
        #expect(!isEmpty(state(.dictations, snapshot, allKinds)))
        #expect(isEmpty(state(.meetings, .empty, allKinds)))
        #expect(isEmpty(state(.notes, .empty, allKinds)))
        #expect(isEmpty(state(.dictations, .empty, allKinds)))
    }

    @Test func nonEmptySectionListsNewestFirst() {
        let middle = Date(timeIntervalSince1970: 1_700_000_100)
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", middle), item("a", "Alpha", older), item("b", "Beta", older)],
            notes: [item("n", "Shopping", newer)],
            dictations: [item("d", "Dictation", older)]
        )
        let home = rows(state(.home, snapshot, allKinds))
        #expect(home.map(\.title) == ["Shopping", "Standup", "Dictation", "Beta", "Alpha"])
        #expect(home.map(\.createdAt) == [newer, middle, older, older, older])
        // Same instant: id "d" before "b" before "a".
        #expect(home.map(\.id) == ["note:n", "meeting:m", "dictation:d", "meeting:b", "meeting:a"])

        let meetings = rows(state(.meetings, snapshot, allKinds))
        #expect(meetings.map(\.title) == ["Standup", "Beta", "Alpha"])
        #expect(meetings.map(\.id) == ["meeting:m", "meeting:b", "meeting:a"])
        #expect(rows(state(.notes, snapshot, allKinds)).map(\.title) == ["Shopping"])
        #expect(rows(state(.dictations, snapshot, allKinds)).map(\.title) == ["Dictation"])
    }

    @Test func itemsTakeTheirListsKindAndDictationsShowTheirPreview() {
        let snapshot = LibrarySnapshot(
            dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: older, preview: "Send the pricing deck")])
        let dictation = state(.dictations, snapshot, .shipping)
        #expect(dictation.items.map(\.kind) == [.dictation])
        #expect(rows(dictation).map(\.title) == ["Send the pricing deck"])
        let item = LibraryItem(id: "n", title: "Plan", createdAt: older)
        #expect(item.kind == .note && item.folderID == nil && item.tagIDs.isEmpty && item.preview == nil)
    }

    @Test func shippingSidebarAndEmptyCopy() {
        #expect(
            LibrarySectionRegistry.shipping.visibleSections.map(\.title) == [
                "Home", "Calendar", "Ask", "Notes", "Meetings", "Dictations", "People", "Graph", "Action items",
                "Inbox", "Folders",
                "Tags",
                "Trash", "Sources",
            ])
        let copies: [(LibrarySection, String, String)] = [
            (.home, "Nothing here yet", "Notes, meetings and dictations you make or record on this Mac appear here."),
            (
                .meetings, "Your next call lands here",
                "Halo notices when Zoom, Meet or Teams starts using the mic and asks before it records."
            ),
            (.notes, "No notes yet", "Notes you write stay on this Mac, encrypted, with their history."),
            (.dictations, "No dictations yet", "Hold Fn in any app and speak."),
        ]
        for (section, title, sentence) in copies {
            let registry = section == .home ? LibrarySectionRegistry.shipping : allKinds
            let copy = EmptyStateCopy.section(section, registry: registry, keyName: "Fn")
            #expect(copy.title == title)
            #expect(copy.sentence == sentence)
            #expect(rows(state(section, .empty, registry)).isEmpty)
        }
        // The Notes empty state has one action, New Note (add-notes-editor D18).
        let notes = EmptyStateCopy.section(.notes, registry: .shipping, keyName: "Fn")
        #expect(notes.action == .newNote)
        #expect(notes.action?.title == "New Note")
    }

    // MARK: Display values (task 8.6)

    private let enUS = LibraryTestSupport.calendar("America/Los_Angeles")

    @Test func trashRowWording() {
        let trashedAt = LibraryTestSupport.instant("2026-11-20T12:00:00Z")
        let row = TrashRowState(
            id: "n", title: "Q1 planning", trashedAt: trashedAt,
            eraseAt: trashedAt.addingTimeInterval(30 * 24 * 3600),
            now: LibraryTestSupport.instant("2026-12-04T12:00:00Z"), calendar: enUS)
        #expect(row.erasedText == "Erased in 16 days")
        #expect(row.trashedText == "Trashed 11/20/2026")
        #expect(row.trashedDate == "11/20/2026")
        #expect(row.accessibilityLabel == "Q1 planning, Note, Trashed 11/20/2026, Erased in 16 days")
        let almost = TrashRowState(
            id: "n", title: "Q1 planning", trashedAt: trashedAt,
            eraseAt: LibraryTestSupport.instant("2026-12-05T11:00:00Z"),
            now: LibraryTestSupport.instant("2026-12-04T12:00:00Z"), calendar: enUS)
        #expect(almost.erasedText == "Erased today")
        let partial = TrashRowState(
            id: "n", title: "Q1 planning", trashedAt: trashedAt,
            eraseAt: LibraryTestSupport.instant("2026-12-06T00:00:00Z"),
            now: LibraryTestSupport.instant("2026-12-04T12:00:00Z"), calendar: enUS)
        #expect(partial.erasedText == "Erased in 2 days")
    }

    @Test func copyNamesNoHiddenKind() {
        let registry = LibraryTestSupport.dictationsOnly
        var copies = registry.visibleSections.map {
            EmptyStateCopy.section($0, registry: registry, keyName: "Fn")
        }
        copies.append(.unavailable(registry: registry))
        for copy in copies {
            let text = (copy.title + " " + copy.sentence).lowercased()
            #expect(!text.contains("meeting") && !text.contains("note"), "\(copy)")
        }
        // With only dictations, Home says how to dictate, as Dictations does.
        #expect(copies[0] == copies[1])
        #expect(copies[0].sentence == "Hold Fn in any app and speak.")
        #expect(copies[0].action == .dictationSettings)
        #expect(copies[1].action?.title == "Dictation Settings…")
        #expect(copies[2].title == "Couldn't open your library")
        #expect(copies[2].sentence == "Your dictations are still on this Mac.")
        #expect(copies[2].action?.title == "Try Again")
        let unavailable = EmptyStateCopy.unavailable(registry: .shipping)
        #expect(unavailable.title == "Couldn't open your library")
        #expect(unavailable.sentence == "Your chats, notes, meetings and dictations are still on this Mac.")
        #expect(unavailable.action?.title == "Try Again")
        let fixture = EmptyStateCopy.section(.home, registry: LibraryTestSupport.fixtureRegistry, keyName: "Fn")
        #expect(fixture.sentence == "Notes and dictations you make on this Mac appear here.")
        #expect(
            EmptyStateCopy.unavailable(registry: LibraryTestSupport.fixtureRegistry).sentence
                == "Your notes and dictations are still on this Mac.")
        // QA RES-3: a full disk is named, with what to do, and Try Again stays.
        let full = EmptyStateCopy.unavailable(registry: .shipping, outOfSpace: true)
        #expect(full.title == "Your Mac is out of space")
        #expect(
            full.sentence
                == "Your chats, notes, meetings and dictations are still on this Mac. Free up some space, then try again."
        )
        #expect(full.action == .tryAgain)
    }

    @Test func dictationsSentenceNamesTheKey() {
        let copy = EmptyStateCopy.section(.dictations, registry: .shipping, keyName: "Right Option")
        #expect(copy.sentence == "Hold Right Option in any app and speak.")
        #expect(!copy.sentence.contains("Fn"))
    }

    @Test func emptyHomeExplainsAReservedShortcutAndKeepsSettingsAvailable() {
        let dictationsOnly = LibrarySectionRegistry(shipped: [.home, .dictations])
        let copy = EmptyStateCopy.section(.home, registry: dictationsOnly, keyName: nil)
        #expect(copy.title == "No dictations yet")
        #expect(copy.sentence == "VoiceOver uses Control and Option. Choose another key in Dictation Settings.")
        #expect(copy.action == .dictationSettings)
        // With notes and meetings shipped, Home names the kinds and advertises no key (add-meeting-capture).
        let shipping = EmptyStateCopy.section(.home, registry: .shipping, keyName: nil)
        #expect(shipping.sentence == "Notes, meetings and dictations you make or record on this Mac appear here.")
        #expect(!shipping.sentence.contains("Control"))
        #expect(shipping.action == .dictationSettings)
    }

    @Test func unavailableNeverShowsTheLibraryEmptyCopy() {
        let empty = EmptyStateCopy.section(.dictations, registry: .shipping, keyName: "Fn")
        for content in [CollectionContent.libraryEmpty, .items] {
            let body = LibraryBody.resolve(
                load: .unavailable, elapsed: 5, content: content, empty: empty, registry: .shipping)
            #expect(body == .unavailable(.unavailable(registry: .shipping)))
            #expect(body != .empty(empty))
            let full = LibraryBody.resolve(
                load: .unavailable, elapsed: 5, content: content, empty: empty, registry: .shipping, outOfSpace: true)
            #expect(full == .unavailable(.unavailable(registry: .shipping, outOfSpace: true)))
        }
        #expect(
            LibraryBody.resolve(load: .ready, elapsed: 0, content: .libraryEmpty, empty: empty, registry: .shipping)
                == .empty(empty))
        #expect(
            LibraryBody.resolve(load: .loading, elapsed: 0.2, content: .libraryEmpty, empty: empty, registry: .shipping)
                == .blank)
        #expect(
            LibraryBody.resolve(load: .loading, elapsed: 0.3, content: .libraryEmpty, empty: empty, registry: .shipping)
                == .skeleton)
        #expect(!LibraryLoadState.ready.showsSkeleton(elapsed: 1))
    }

    @Test func similarItemsLeaveOutWhatTheWordsFound() {
        let now = LibraryTestSupport.now
        func hit(_ id: String, _ kind: ItemKind) -> SearchHitValue {
            SearchHitValue(id: id, kind: kind, title: id, createdAt: now, excerpt: nil)
        }
        var results = SearchResultsState(
            query: "roof", groups: [SearchGroupValue(kind: .dictation, hits: [hit("a", .dictation)], total: 1)],
            problems: [], section: .home, registry: LibraryTestSupport.fixtureRegistry, kinds: [.dictation, .note],
            range: nil, calendar: enUS, now: now)
        results.addSimilar([hit("b", .note), hit("a", .dictation), hit("c", .dictation)], calendar: enUS)
        #expect(results.similar.map(\.id) == ["note:b", "dictation:c"])
        #expect(results.total == 1)
    }

    @Test func rangeScopedNoResultOffersSearchAllTimeOnly() {
        let now = LibraryTestSupport.now
        let week = LensRangeOption.thisWeek.interval(now: now, calendar: enUS)
        let results = SearchResultsState(
            query: "pricing", groups: [], problems: [], section: .dictations,
            registry: LibraryTestSupport.fixtureRegistry, kinds: [.dictation], range: week, calendar: enUS, now: now)
        #expect(results.noResult?.sentence == "No matches for 'pricing' in dictations this week.")
        #expect(results.noResult?.action == .searchAllTime)
        #expect(results.noResult?.action?.title == "Search All Time")
    }

    @Test(arguments: [LensRangeOption.last7Days, .last30Days])
    func noResultNamesTheRollingLensRange(_ option: LensRangeOption) throws {
        let now = LibraryTestSupport.now
        let range = try #require(option.interval(now: now, calendar: enUS))
        let results = SearchResultsState(
            query: "pricing", groups: [], problems: [], section: .dictations,
            registry: .shipping, kinds: [.dictation], range: range, calendar: enUS, now: now)
        #expect(
            results.noResult
                == SearchNoResult(
                    sentence: "No matches for 'pricing' in dictations in the \(option.title.lowercased()).",
                    action: .searchAllTime))
    }

    @Test func noResultUsesTheChosenPresetWhenIntervalsMatch() throws {
        // December 5 is a Saturday in this Sunday-first calendar.
        let now = LibraryTestSupport.local(enUS, 2026, 12, 5)
        let week = try #require(LensRangeOption.thisWeek.interval(now: now, calendar: enUS))
        try #require(week == LensRangeOption.last7Days.interval(now: now, calendar: enUS))
        let results = SearchResultsState(
            query: "pricing", groups: [], problems: [], section: .dictations,
            registry: .shipping, kinds: [.dictation], range: week, calendar: enUS, now: now,
            rangePreset: .last7Days)
        #expect(results.noResult?.sentence == "No matches for 'pricing' in dictations in the last 7 days.")
    }

    @Test func noResultActionsFollowTheScope() {
        let now = LibraryTestSupport.now
        let dictationsOnly = SearchResultsState(
            query: "x", groups: [SearchGroupValue(kind: .dictation, hits: [], total: 0)], problems: [],
            section: .dictations, registry: LibraryTestSupport.dictationsOnly, kinds: [.dictation], range: nil,
            calendar: enUS, now: now)
        #expect(
            dictationsOnly.noResult == SearchNoResult(sentence: "No matches for 'x' in dictations.", action: nil))
        let shipping = SearchResultsState(
            query: "x", groups: [SearchGroupValue(kind: .dictation, hits: [], total: 0)], problems: [],
            section: .dictations, registry: .shipping, kinds: [.dictation], range: nil, calendar: enUS, now: now)
        #expect(
            shipping.noResult
                == SearchNoResult(sentence: "No matches for 'x' in dictations.", action: .searchEverything))
        let fixture = SearchResultsState(
            query: "x", groups: [], problems: [], section: .dictations, registry: LibraryTestSupport.fixtureRegistry,
            kinds: [.dictation], range: nil, calendar: enUS, now: now)
        #expect(fixture.noResult?.action == .searchEverything)
        let home = SearchResultsState(
            query: "pricing tiers", groups: [], problems: [], section: .home,
            registry: LibraryTestSupport.fixtureRegistry, kinds: [.note, .dictation], range: nil, calendar: enUS,
            now: now)
        #expect(
            home.noResult
                == SearchNoResult(sentence: "No matches for 'pricing tiers' in notes or dictations.", action: nil))
        let three = SearchResultsState(
            query: "x", groups: [], problems: [], section: .home, registry: LibraryTestSupport.fixtureRegistry,
            kinds: [.note, .meeting, .dictation], range: nil, calendar: enUS, now: now)
        #expect(three.noResult?.sentence == "No matches for 'x' in notes, meetings, or dictations.")
    }

    @Test func resultGroupsExcerptsAndCaps() {
        let now = LibraryTestSupport.now
        let created = LibraryTestSupport.local(enUS, 2026, 12, 4, 15, 42)
        let hits = [
            SearchHitValue(
                id: "d1", kind: .dictation, title: "Send the pricing deck", createdAt: created,
                excerpt: "Send the \u{E000}pricing\u{E001} deck"),
            SearchHitValue(id: "d2", kind: .dictation, title: "Filters only", createdAt: created, excerpt: nil),
        ]
        let results = SearchResultsState(
            query: "pricing", groups: [SearchGroupValue(kind: .dictation, hits: hits, total: 1_204)], problems: [],
            section: .home, registry: .shipping, kinds: [.dictation], range: nil, calendar: enUS, now: now)
        #expect(results.noResult == nil)
        #expect(results.groups.map(\.title) == ["Dictations"])
        #expect(results.groups[0].cappedText == "showing 2 of 1,204")
        #expect(SearchResultGroup.orderTitle == "Best matches")
        let row = results.groups[0].rows[0]
        #expect(
            row.excerpt == [
                ExcerptRun(text: "Send the ", isMatch: false), ExcerptRun(text: "pricing", isMatch: true),
                ExcerptRun(text: " deck", isMatch: false),
            ])
        // The drawn excerpt: matched runs carry the "match" attribute VoiceOver announces (D21).
        let attributed = SearchResultsView.styled(row.excerpt!)
        #expect(String(attributed.characters) == "Send the pricing deck")
        let matched = attributed.runs.filter { $0.accessibilityTextCustom == ["match"] }
        #expect(matched.map { String(attributed[$0.range].characters) } == ["pricing"])
        #expect(results.groups[0].rows[1].excerpt == nil)
        // A long lead is cut at a word, so the match stays in the two lines a row draws; line breaks become spaces.
        let long = Excerpt.runs(
            "\u{2026}one two three four five six seven eight\n\nnine ten \u{E000}pricing\u{E001} deck")
        #expect(
            Excerpt.drawn(long, line: 24) == [
                ExcerptRun(text: "\u{2026}five six seven eight  nine ten ", isMatch: false),
                ExcerptRun(text: "pricing", isMatch: true), ExcerptRun(text: " deck", isMatch: false),
            ])
        // With room for all of it, nothing is cut.
        #expect(Excerpt.drawn(long, line: 80).first?.text.hasPrefix("\u{2026}one two") == true)
        #expect(Excerpt.drawn(row.excerpt!, line: 34) == row.excerpt)
        #expect(row.accessibilityLabel == "3:42 PM, Send the pricing deck, dictation")
        let days = results.days(calendar: enUS, now: now)
        #expect(days.map(\.header) == ["Today"])
        #expect(days.map(\.date) == ["Fri, Dec 4"])
        #expect(days[0].rows.count == 2)
    }

    @Test func rowAndDayLabels() {
        let created = LibraryTestSupport.local(enUS, 2026, 12, 4, 15, 42)
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(id: "a", title: "Dictation", createdAt: created, preview: "Send the pricing deck"),
            LibraryItem(id: "b", title: "Dictation", createdAt: created.addingTimeInterval(-60), preview: "Two"),
            LibraryItem(id: "c", title: "Dictation", createdAt: created.addingTimeInterval(-120), preview: "Three"),
        ])
        let state = LibraryViewState(section: .home, snapshot: snapshot)
        let rail = state.rail(lens: .allTime, kinds: [.dictation], calendar: enUS, now: LibraryTestSupport.now)
        #expect(rail.rows.last?.accessibilityLabel == "3:42 PM, Send the pricing deck, dictation")
        let list = state.list(lens: .allTime, kinds: [.dictation], sort: ListSort(), calendar: enUS)
        #expect(list[0].accessibilityLabel == "3:42 PM, Send the pricing deck, dictation")
        let grid = CalendarGrid.month(containing: created, calendar: enUS, items: state.items)
        let cell = grid.days.first { $0.date == enUS.startOfDay(for: created) }!
        #expect(cell.accessibilityLabel(calendar: enUS) == "Friday, December 4, 3 dictations")
        #expect(cell.overflowLabel(calendar: enUS) == nil)
        let empty = grid.days.first { $0.date != cell.date }!
        #expect(empty.accessibilityLabel(calendar: enUS).hasSuffix(", nothing"))
    }

    @Test func noCopyHasAnEmDashTODOOrComingSoon() {
        let now = LibraryTestSupport.now
        var strings: [String] = []
        for registry in [LibrarySectionRegistry.shipping, LibraryTestSupport.fixtureRegistry] {
            for section in LibrarySection.allCases {
                let copy = EmptyStateCopy.section(section, registry: registry, keyName: "Fn")
                strings += [copy.title, copy.sentence, copy.action?.title ?? ""]
                strings += LibraryViewMode.modes(for: section).map(\.title)
            }
            let unavailable = EmptyStateCopy.unavailable(registry: registry)
            strings += [unavailable.title, unavailable.sentence, unavailable.action?.title ?? ""]
            let palette = CommandOverlayState(
                mode: .palette,
                context: PaletteContext(registry: registry, section: .calendar, mode: .list, hasLastTranscript: true),
                catalog: OverlayCatalog(snapshot: .empty, registry: registry))
            strings += palette.rows.map(\.title)
            strings += LibraryShortcuts.table(registry: registry).map(\.meaning)
            strings += LibrarySection.allCases.map(\.title)
        }
        strings += [EmptyStateCopy.folder(named: "Clients").sentence, EmptyStateCopy.tag("review").title]
        strings += LensRangeOption.allCases.map(\.title)
        strings += KindSelection.options(registry: LibraryTestSupport.fixtureRegistry).map(\.title)
        strings += [SearchNoResult.Action.searchAllTime.title, SearchNoResult.Action.searchEverything.title]
        for action in [FilteredEmpty.Action.showAllTime, .clearTags, .showAllKinds] {
            strings.append(FilteredEmpty(title: "", sentence: "", action: action).actionTitle)
        }
        let snapshot = LibrarySnapshot(dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: now)])
        let home = LibraryViewState(section: .home, snapshot: snapshot)
        let day = LensRangeOption.today.interval(now: now.addingTimeInterval(-7 * 24 * 3600), calendar: enUS)
        if case .filteredEmpty(let filtered) = home.content(
            lens: Lens(range: day), kinds: [.dictation], calendar: enUS, now: now)
        {
            strings += [filtered.title, filtered.sentence]
        } else {
            Issue.record("expected the filtered-empty state")
        }
        for string in strings {
            #expect(!string.contains("\u{2014}"), "\(string)")
            #expect(!string.contains("TODO"), "\(string)")
            #expect(!string.lowercased().contains("coming soon"), "\(string)")
        }
    }

    private func state(
        _ section: LibrarySection, _ snapshot: LibrarySnapshot, _ registry: LibrarySectionRegistry
    ) -> LibraryViewState {
        LibraryViewState(section: section, snapshot: snapshot, registry: registry)
    }

    /// The List's rows, every kind asked for, as the window draws them.
    private func rows(_ state: LibraryViewState) -> [ListRow] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return state.list(lens: .allTime, kinds: Set(ItemKind.allCases), sort: ListSort(), calendar: calendar)
    }

    /// The library-empty state: the section has no visible item at all.
    private func isEmpty(_ state: LibraryViewState) -> Bool {
        state.content(lens: .allTime, kinds: Set(ItemKind.allCases), calendar: .current) == .libraryEmpty
    }

    private func item(_ id: String, _ title: String, _ createdAt: Date) -> LibraryItem {
        LibraryItem(id: id, title: title, createdAt: createdAt)
    }
}
