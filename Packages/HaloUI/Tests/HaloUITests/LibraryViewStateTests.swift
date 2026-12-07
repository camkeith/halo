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
        #expect(state(.home, .empty, allKinds).isEmpty)
        let meetings = LibrarySnapshot(meetings: [item("m", "Standup", older)])
        #expect(!state(.home, meetings, allKinds).isEmpty)
        let notes = LibrarySnapshot(notes: [item("n", "Shopping", older)])
        #expect(!state(.home, notes, allKinds).isEmpty)
        let dictations = LibrarySnapshot(dictations: [item("d", "Dictation", older)])
        #expect(!state(.home, dictations, allKinds).isEmpty)
    }

    @Test func hiddenKindsDoNotFillHome() {
        let hidden = LibrarySnapshot(meetings: [item("m", "Standup", older)], notes: [item("n", "Shopping", older)])
        let home = state(.home, hidden, .shipping)
        #expect(home.isEmpty)
        #expect(home.rows.isEmpty)
    }

    @Test func eachSectionIsEmptyOnItsOwnCount() {
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", older)],
            notes: [],
            dictations: [item("d", "Dictation", newer)]
        )
        #expect(!state(.meetings, snapshot, allKinds).isEmpty)
        #expect(state(.notes, snapshot, allKinds).isEmpty)
        #expect(!state(.dictations, snapshot, allKinds).isEmpty)
        #expect(state(.meetings, .empty, allKinds).isEmpty)
        #expect(state(.notes, .empty, allKinds).isEmpty)
        #expect(state(.dictations, .empty, allKinds).isEmpty)
    }

    @Test func nonEmptySectionListsTitleAndTimestampNewestFirst() {
        let middle = Date(timeIntervalSince1970: 1_700_000_100)
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", middle), item("a", "Alpha", older), item("b", "Beta", older)],
            notes: [item("n", "Shopping", newer)],
            dictations: [item("d", "Dictation", older)]
        )
        let home = state(.home, snapshot, allKinds)
        #expect(home.rows.map(\.title) == ["Shopping", "Standup", "Dictation", "Beta", "Alpha"])
        #expect(
            home.rows.map(\.timestamp) == [
                "2023-11-14 22:18", "2023-11-14 22:15", "2023-11-14 22:13", "2023-11-14 22:13", "2023-11-14 22:13",
            ]
        )
        // Same instant: id "d" before "b" before "a".
        #expect(home.rows.map(\.id) == ["note:n", "meeting:m", "dictation:d", "meeting:b", "meeting:a"])

        let meetings = state(.meetings, snapshot, allKinds)
        #expect(meetings.rows.map(\.title) == ["Standup", "Beta", "Alpha"])
        #expect(meetings.rows.map(\.id) == ["meeting:m", "meeting:b", "meeting:a"])

        let notes = state(.notes, snapshot, allKinds)
        #expect(notes.rows.map(\.title) == ["Shopping"])
        #expect(notes.rows.map(\.timestamp) == ["2023-11-14 22:18"])

        let dictations = state(.dictations, snapshot, allKinds)
        #expect(dictations.rows.map(\.title) == ["Dictation"])
        #expect(dictations.rows.map(\.timestamp) == ["2023-11-14 22:13"])
    }

    @Test func itemsTakeTheirListsKindAndDictationsShowTheirPreview() {
        let snapshot = LibrarySnapshot(
            dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: older, preview: "Send the pricing deck")])
        let dictation = state(.dictations, snapshot, .shipping)
        #expect(dictation.items.map(\.kind) == [.dictation])
        #expect(dictation.rows.map(\.title) == ["Send the pricing deck"])
        let item = LibraryItem(id: "n", title: "Plan", createdAt: older)
        #expect(item.kind == .note && item.folderID == nil && item.tagIDs.isEmpty && item.preview == nil)
    }

    @Test func shippingSidebarIsHomeAndDictations() {
        #expect(LibrarySectionRegistry.shipping.visibleSections.map(\.title) == ["Home", "Dictations"])
        let copies: [(LibrarySection, String, String)] = [
            (.home, "Nothing here yet", "Dictations you make on this Mac appear here."),
            (.meetings, "No meetings yet", "Meetings you record on this Mac appear here."),
            (.notes, "No notes yet", "Notes you keep on this Mac appear here."),
            (.dictations, "No dictations yet", "Hold Fn in another app. The dictation appears here."),
        ]
        for (section, title, sentence) in copies {
            let state = state(section, .empty, section == .home ? .shipping : allKinds)
            #expect(state.emptyTitle == title)
            #expect(state.emptySentence == sentence)
            #expect(state.navigationTitle == section.title)
            #expect(state.rows.isEmpty)
        }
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
        #expect(row.accessibilityLabel == "Q1 planning, Trashed 11/20/2026, Erased in 16 days")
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

    @Test func shippingCopyNamesNoHiddenKind() {
        var copies = LibrarySectionRegistry.shipping.visibleSections.map {
            EmptyStateCopy.section($0, registry: .shipping, keyName: "Fn")
        }
        copies.append(.unavailable(registry: .shipping))
        for copy in copies {
            let text = (copy.title + " " + copy.sentence).lowercased()
            #expect(!text.contains("meeting") && !text.contains("note"), "\(copy)")
        }
        #expect(copies[0].sentence == "Dictations you make on this Mac appear here.")
        #expect(copies[0].action == .dictationSettings)
        #expect(copies[1].action?.title == "Dictation Settings…")
        #expect(copies[2].title == "Couldn't open your library")
        #expect(copies[2].sentence == "Your dictations are still on this Mac.")
        #expect(copies[2].action?.title == "Try Again")
        let fixture = EmptyStateCopy.section(.home, registry: LibraryTestSupport.fixtureRegistry, keyName: "Fn")
        #expect(fixture.sentence == "Notes and dictations you make on this Mac appear here.")
        #expect(
            EmptyStateCopy.unavailable(registry: LibraryTestSupport.fixtureRegistry).sentence
                == "Your notes and dictations are still on this Mac.")
    }

    @Test func dictationsSentenceNamesTheKey() {
        let copy = EmptyStateCopy.section(.dictations, registry: .shipping, keyName: "Right Option")
        #expect(copy.sentence == "Hold Right Option in another app. The dictation appears here.")
        #expect(!copy.sentence.contains("Fn"))
        #expect(
            LibraryViewState(section: .dictations, snapshot: .empty).emptyCopy(keyName: "Right Option") == copy)
    }

    @Test func unavailableNeverShowsTheLibraryEmptyCopy() {
        let empty = EmptyStateCopy.section(.dictations, registry: .shipping, keyName: "Fn")
        for content in [CollectionContent.libraryEmpty, .items] {
            let body = LibraryBody.resolve(
                load: .unavailable, elapsed: 5, content: content, empty: empty, registry: .shipping)
            #expect(body == .unavailable(.unavailable(registry: .shipping)))
            #expect(body != .empty(empty))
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

    @Test func noResultActionsFollowTheScope() {
        let now = LibraryTestSupport.now
        let shipping = SearchResultsState(
            query: "x", groups: [SearchGroupValue(kind: .dictation, hits: [], total: 0)], problems: [],
            section: .dictations, registry: .shipping, kinds: [.dictation], range: nil, calendar: enUS, now: now)
        #expect(shipping.noResult == SearchNoResult(sentence: "No matches for 'x' in dictations.", action: nil))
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
        #expect(results.groups[0].cappedText == "Showing 2 of 1,204")
        let row = results.groups[0].rows[0]
        #expect(
            row.excerpt == [
                ExcerptRun(text: "Send the ", isMatch: false), ExcerptRun(text: "pricing", isMatch: true),
                ExcerptRun(text: " deck", isMatch: false),
            ])
        let attributed = row.attributedExcerpt!
        #expect(String(attributed.characters) == "Send the pricing deck")
        let matched = attributed.runs.filter { $0.accessibilityTextCustom == ["match"] }
        #expect(matched.map { String(attributed[$0.range].characters) } == ["pricing"])
        #expect(results.groups[0].rows[1].excerpt == nil)
        #expect(row.accessibilityLabel == "3:42 PM, Send the pricing deck, dictation")
        let days = results.days(calendar: enUS, now: now)
        #expect(days.map(\.header) == ["Today"])
        #expect(days[0].rows.count == 2)
    }

    @Test func rowAndDayLabels() {
        let created = LibraryTestSupport.local(enUS, 2026, 12, 4, 15, 42)
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(id: "a", title: "Dictation", createdAt: created, preview: "Send the pricing deck"),
            LibraryItem(id: "b", title: "Dictation", createdAt: created.addingTimeInterval(-60), preview: "Two"),
            LibraryItem(id: "c", title: "Dictation", createdAt: created.addingTimeInterval(-120), preview: "Three"),
        ])
        let state = LibraryViewState(section: .home, snapshot: snapshot, timeZone: enUS.timeZone)
        let days = state.timeline(lens: .allTime, kinds: [.dictation], calendar: enUS, now: LibraryTestSupport.now)
        #expect(days[0].rows[0].accessibilityLabel == "3:42 PM, Send the pricing deck, dictation")
        let list = state.list(lens: .allTime, kinds: [.dictation], sort: ListSort(), calendar: enUS)
        #expect(list[0].accessibilityLabel == "3:42 PM, Send the pricing deck, dictation")
        let grid = CalendarGrid.month(containing: created, calendar: enUS, items: state.items)
        let cell = grid.days.first { $0.date == enUS.startOfDay(for: created) }!
        #expect(cell.accessibilityLabel(calendar: enUS) == "Friday 4 December, 3 dictations")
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
                context: PaletteContext(registry: registry, section: .home, mode: .calendar, hasLastTranscript: true),
                catalog: OverlayCatalog(snapshot: .empty, registry: registry))
            strings += palette.rows.map(\.title)
            strings += LibraryShortcuts.table(registry: registry).map(\.meaning)
            strings += LibrarySection.allCases.map(\.title)
        }
        strings += [EmptyStateCopy.folder(named: "Clients").sentence, EmptyStateCopy.tag("review").title]
        strings += LensRangeOption.allCases.map(\.title) + [CustomRange.endBeforeStart]
        strings += KindSelection.options(registry: LibraryTestSupport.fixtureRegistry).map(\.title)
        strings += [SearchNoResult.Action.searchAllTime.title, SearchNoResult.Action.searchEverything.title]
        for action in [FilteredEmpty.Action.showAllTime, .clearTags, .showAllKinds] {
            strings.append(FilteredEmpty(title: "", sentence: "", action: action).actionTitle)
        }
        let snapshot = LibrarySnapshot(dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: now)])
        let home = LibraryViewState(section: .home, snapshot: snapshot, timeZone: enUS.timeZone)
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
        LibraryViewState(section: section, snapshot: snapshot, registry: registry, timeZone: zone)
    }

    private func item(_ id: String, _ title: String, _ createdAt: Date) -> LibraryItem {
        LibraryItem(id: id, title: title, createdAt: createdAt)
    }
}
