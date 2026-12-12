import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// The window state the views draw and change (design.md D2 to D7, D10, D13).
@Suite struct LibraryWindowStateTests {
    private let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
    private let now = LibraryTestSupport.now

    private func state(
        _ registry: LibrarySectionRegistry = LibraryTestSupport.fixtureRegistry, snapshot: LibrarySnapshot? = nil
    ) -> LibraryWindowState {
        LibraryWindowState(
            registry: registry, snapshot: snapshot ?? fixture, calendar: calendar, fixedNow: now)
    }

    private var fixture: LibrarySnapshot {
        LibrarySnapshot(
            notes: [
                LibraryItem(id: "n1", title: "Plan", createdAt: now.addingTimeInterval(-60), folderID: "f1"),
                LibraryItem(id: "n2", title: "Draft", createdAt: now.addingTimeInterval(-120), tagIDs: ["t2"]),
            ],
            dictations: [
                LibraryItem(id: "d1", title: "Dictation", createdAt: now.addingTimeInterval(-30), preview: "Send it"),
                LibraryItem(id: "d2", title: "Dictation", createdAt: now.addingTimeInterval(-90), preview: "Call Ana"),
            ],
            folders: [
                LibraryFolder(id: "f0", name: "Work", noteCount: 0),
                LibraryFolder(id: "f1", parentID: "f0", name: "Clients", noteCount: 1),
            ],
            tags: [LibraryTag(id: "t1", path: "project", noteCount: 0), LibraryTag(id: "t2", path: "project/halo")])
    }

    @Test func lensMenuOffersBothRollingRanges() {
        #expect(
            LensRangeOption.allCases.map(\.title) == [
                "All time", "Today", "This week", "Last 7 days", "This month", "Last 30 days", "Custom…",
            ])
    }

    @Test func applyingTheOpeningRangeStoresARollingPreset() throws {
        var state = state()
        let opening = try #require(state.rangePickerState.range)
        #expect(opening == LensRangeOption.last7Days.interval(now: now, calendar: calendar))
        #expect(state.effectiveLens.range == nil, "opening the picker does not change the Lens")
        state.applyPickerRange(opening, preset: nil)
        #expect(state.rangeOption == .last7Days)

        let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: now))
        state.fixedNow = nextDay
        #expect(state.effectiveLens.range == LensRangeOption.last7Days.interval(now: nextDay, calendar: calendar))
        #expect(state.effectiveLens.range != opening)
        #expect(state.rangeOption == .last7Days)
        state.applyPickerRange(range(3, 5), preset: nil)
        #expect(state.lens.rangePreset == nil)
    }

    @Test func choosingAChipKeepsItsPresetWhenAnotherPresetHasTheSameDays() throws {
        var state = state()
        state.calendar.firstWeekday = 1
        state.fixedNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 5))!
        let week = LensRangeOption.thisWeek.interval(now: state.now, calendar: state.calendar)
        #expect(week == LensRangeOption.last7Days.interval(now: state.now, calendar: state.calendar))

        var picker = state.rangePickerState
        #expect(picker.chooseChip(.range(.last7Days)) == .apply)
        let selection = try #require(picker.applySelection)
        guard case .range(let range) = selection.value else {
            Issue.record("Expected the chip to apply a range")
            return
        }
        state.applyPickerRange(range, preset: selection.rangePreset)
        #expect(state.rangeOption == .last7Days)
    }

    @Test func aChipAppliedAcrossMidnightKeepsTheDaysItSelected() throws {
        var state = state()
        let afterMidnight = december(8, hour: 0)
        state.fixedNow = afterMidnight.addingTimeInterval(-1)
        var picker = state.rangePickerState
        #expect(picker.chooseChip(.range(.last7Days)) == .apply)
        let selection = try #require(picker.applySelection)
        guard case .range(let chosen) = selection.value else {
            Issue.record("Expected the chip to apply a range")
            return
        }
        #expect(chosen == range(1, 8))
        #expect(chosen == picker.range)
        #expect(selection.rangePreset == .last7Days)
        picker.beginDrag(at: december(5))
        #expect(picker.range != chosen, "later picker edits cannot change the captured result")

        state.fixedNow = afterMidnight
        #expect(DateRangePreset.last7Days.interval(now: state.now, calendar: calendar) == range(2, 9))
        state.applyPickerRange(chosen, preset: selection.rangePreset)
        #expect(state.effectiveLens.range == chosen)
        #expect(state.lens.rangePreset == nil)
        #expect(state.rangeOption == .custom)
        #expect(state.rangeTitle(for: state.rangeOption) == "Dec 1 to 7")
    }

    @Test func applyingAnUnchangedOpeningRangeKeepsTheExistingPreset() throws {
        var state = state()
        state.calendar.firstWeekday = 1
        state.fixedNow = LibraryTestSupport.local(calendar, 2026, 12, 5)
        state.lens.rangePreset = .last7Days
        var picker = state.rangePickerState
        let opening = try #require(picker.range)
        #expect(opening == LensRangeOption.thisWeek.interval(now: state.now, calendar: state.calendar))
        #expect(picker.pressReturn() == .apply)
        state.applyPickerRange(opening, preset: picker.appliedRangePreset)

        state.fixedNow = LibraryTestSupport.local(calendar, 2026, 12, 6)
        #expect(state.rangeOption == .last7Days)
        let rolling = LensRangeOption.last7Days.interval(now: state.now, calendar: state.calendar)
        #expect(state.effectiveLens.range == rolling)
    }

    @Test func homeCollectionModesKeepBothEndsOfTheRollingLens() {
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(
                id: "before", title: "Earlier dictation",
                createdAt: LibraryTestSupport.local(calendar, 2026, 11, 30)),
            LibraryItem(id: "first", title: "First dictation in the range", createdAt: december(1)),
            LibraryItem(id: "last", title: "Last dictation in the range", createdAt: december(7)),
            LibraryItem(id: "next", title: "Next dictation", createdAt: december(8)),
        ])
        var state = state(.shipping, snapshot: snapshot)
        state.calendar.firstWeekday = 1
        state.fixedNow = december(7)
        state.setMode(.timeline)
        state.chooseLensRangePreset(.last7Days)
        #expect(state.timelineDays.flatMap(\.rows).map(\.itemID) == ["last", "first"])

        state.setMode(.list)
        #expect(state.lens.rangePreset == .last7Days)
        #expect(state.effectiveLens.range == range(1, 8))
        #expect(state.listRows.map(\.itemID) == ["last", "first"])
        #expect(!state.availableModes.contains(.calendar))

        state.fixedNow = december(8)
        #expect(state.effectiveLens.range == range(2, 9))
        #expect(state.listRows.map(\.itemID) == ["next", "last"])
        #expect(state.registry.shipped.contains(.calendar))
        state.select(.section(.calendar))
        #expect(state.destination == .section(.calendar))
    }

    @Test(arguments: [Calendar.Identifier.gregorian, .hebrew])
    func homeCollectionModesKeepARollingLensAcrossMonths(_ identifier: Calendar.Identifier) throws {
        var civilCalendar = Calendar(identifier: identifier)
        civilCalendar.timeZone = calendar.timeZone
        civilCalendar.firstWeekday = 1
        let monthStart = try #require(civilCalendar.dateInterval(of: .month, for: december(7))?.start)
        func day(_ offset: Int) throws -> Date {
            try #require(civilCalendar.date(byAdding: .day, value: offset, to: monthStart))
        }
        let first = try day(-4)
        let last = try day(2)
        let next = try day(3)
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(id: "before", title: "Earlier dictation", createdAt: try day(-5)),
            LibraryItem(id: "first", title: "First dictation in the range", createdAt: first),
            LibraryItem(id: "last", title: "Last dictation in the range", createdAt: last),
            LibraryItem(id: "next", title: "Next dictation", createdAt: next),
        ])
        var state = LibraryWindowState(registry: .shipping, snapshot: snapshot, calendar: civilCalendar, fixedNow: last)
        state.setMode(.timeline)
        state.chooseLensRangePreset(.last7Days)
        #expect(first < monthStart && monthStart < last)
        #expect(state.effectiveLens.range == DateInterval(start: first, end: next))
        #expect(state.timelineDays.flatMap(\.rows).map(\.itemID) == ["last", "first"])

        state.setMode(.list)
        #expect(state.lens.rangePreset == .last7Days)
        #expect(state.listRows.map(\.itemID) == ["last", "first"])
        state.fixedNow = next
        #expect(state.listRows.map(\.itemID) == ["next", "last"])
        state.setMode(.timeline)
        #expect(state.timelineDays.flatMap(\.rows).map(\.itemID) == ["next", "last"])
        #expect(state.lens.rangePreset == .last7Days)
    }

    @Test func aFixedRangeCanMatchAPresetWithoutBecomingRelative() {
        var state = state()
        state.fixedNow = december(7)
        state.lens.range = range(1, 8)
        #expect(state.rangeOption == .last7Days)
        #expect(state.rangeTitle(for: state.rangeOption) == "Last 7 days")
        state.fixedNow = december(8)
        #expect(state.effectiveLens.range == range(1, 8))
        #expect(state.rangeOption == .custom)
        #expect(state.rangeTitle(for: state.rangeOption) == "Dec 1 to 7")
    }

    @Test(arguments: [DateRangePreset.last7Days, .last30Days])
    func choosingARollingRangeUsesTheMenuPreset(_ preset: DateRangePreset) {
        var state = state()
        state.fixedNow = december(7)
        state.chooseLensRangePreset(preset)
        let lastThirtyDays = DateInterval(
            start: LibraryTestSupport.local(calendar, 2026, 11, 8, 0), end: december(8, hour: 0))
        let expected = preset == .last7Days ? range(1, 8) : lastThirtyDays
        #expect(state.effectiveLens.range == expected)
        #expect(state.rangeOption.preset == preset)
        #expect(state.rangeTitle(for: state.rangeOption) == preset.title)
        #expect(state.lens.showsClear)
        state.lens.range = nil
        #expect(state.rangeOption == .allTime)
        #expect(state.rangeTitle(for: state.rangeOption) == "All time")
        #expect(!state.lens.showsClear)
    }

    @Test func customRangeOpensWithoutChangingTheLensUntilApply() throws {
        var state = state()
        state.fixedNow = december(7)
        #expect(state.rangePickerState.range == range(1, 8))
        #expect(state.rangePickerState.isSelected(.range(.last7Days)))
        var picker = state.rangePickerState
        picker.beginDrag(at: december(4))
        picker.drag(to: december(2))
        picker.endDrag()
        #expect(state.lens == .allTime, "discarding the picker leaves the committed Lens alone")
        #expect(picker.pressReturn() == .apply)
        guard case .range(let chosen) = try #require(picker.applyValue) else {
            Issue.record("Expected the range picker to apply a range")
            return
        }
        state.applyPickerRange(chosen, preset: picker.appliedRangePreset)
        state.fixedNow = december(8)
        #expect(state.effectiveLens.range == range(2, 5))
        #expect(state.rangePickerState.range == range(2, 5))
        #expect(state.rangeOption == .custom)
        #expect(state.rangeTitle(for: state.rangeOption) == "Dec 2 to 4")
        var reopened = state.rangePickerState
        reopened.type("March", at: PickerFixture.editStart)
        let march = DateInterval(
            start: LibraryTestSupport.local(calendar, 2026, 3, 1, 0),
            end: LibraryTestSupport.local(calendar, 2026, 4, 1, 0))
        #expect(reopened.applyValue == .range(march))
        #expect(state.effectiveLens.range == range(2, 5))
    }

    @Test func draggingTheLastSevenDaysKeepsTheLensRelative() throws {
        var state = state()
        state.fixedNow = december(7)
        var picker = state.rangePickerState
        picker.beginDrag(at: december(1))
        picker.drag(to: december(7))
        picker.endDrag()
        #expect(picker.pressReturn() == .apply)
        state.applyPickerRange(try #require(picker.range), preset: picker.appliedRangePreset)
        state.fixedNow = december(8)
        #expect(state.effectiveLens.range == range(2, 9))
        #expect(state.rangeOption == .last7Days)
        #expect(state.rangeTitle(for: state.rangeOption) == "Last 7 days")
        state.applyPickerRange(range(3, 5), preset: nil)
        #expect(state.lens.rangePreset == nil)
    }

    @Test func visibleItemMarksIgnoreTheSelectedRange() {
        let snapshot = LibrarySnapshot(
            notes: [LibraryItem(id: "note", title: "Note", createdAt: december(3))],
            dictations: [
                LibraryItem(id: "first", title: "Dictation", createdAt: december(2)),
                LibraryItem(id: "second", title: "Dictation", createdAt: december(2, hour: 18)),
                LibraryItem(id: "exclusive-end", title: "Dictation", createdAt: december(5, hour: 0)),
            ])
        var state = state(snapshot: snapshot)
        state.lens.range = range(6, 7)
        #expect(state.daysWithItems(in: range(1, 5)) == [december(2, hour: 0), december(3, hour: 0)])
        state.kinds.choose(.kind(.dictation), in: .home)
        #expect(state.daysWithItems(in: range(1, 5)) == [december(2, hour: 0)])
        state.select(.section(.notes))
        #expect(state.daysWithItems(in: range(1, 5)) == [december(3, hour: 0)])
    }

    @Test(arguments: DateRangePreset.allCases)
    func menuAndPickerUseTheSamePreset(_ preset: DateRangePreset) throws {
        let option = try #require(LensRangeOption.allCases.first { $0.preset == preset })
        var state = state()
        state.fixedNow = december(7)
        var picker = state.rangePickerState
        #expect(picker.chooseChip(.range(preset)) == .apply)
        let expected = try #require(preset.interval(now: state.now, calendar: calendar))
        #expect(option.interval(now: state.now, calendar: calendar) == expected)
        #expect(picker.applyValue == .range(expected))
        state.applyPickerRange(expected, preset: picker.appliedRangePreset)
        #expect(state.rangeOption == option)
        #expect(state.rangeTitle(for: state.rangeOption) == option.title)
    }

    private func december(_ day: Int, hour: Int = 12) -> Date {
        LibraryTestSupport.local(calendar, 2026, 12, day, hour)
    }

    private func range(_ start: Int, _ end: Int) -> DateInterval {
        DateInterval(start: december(start, hour: 0), end: december(end, hour: 0))
    }

    @Test func selectingASectionPopsTheStackAndClearsTheSelection() {
        var state = state()
        state.selection = ["dictation:d1"]
        state.open(.item(.dictation, "d1"))
        state.overlay = .palette
        state.select(.section(.notes))
        #expect(state.path.isEmpty)
        #expect(state.selection.isEmpty)
        #expect(state.overlay == nil)
    }

    @Test func backKeepsTheSelection() {
        var state = state()
        state.selection = ["dictation:d1"]
        #expect(!state.canGoBack)
        state.open(.item(.dictation, "d1"))
        #expect(state.canGoBack)
        state.back()
        #expect(state.path.isEmpty)
        #expect(state.selection == ["dictation:d1"])
    }

    @Test func modesFollowTheSection() {
        var state = state(.shipping)
        state.select(.section(.dictations))
        state.setMode(.calendar)
        #expect(state.mode == .timeline)
        state.setMode(.list)
        #expect(state.mode == .list)
        state.select(.section(.home))
        #expect(state.mode == .timeline)
        #expect(state.availableModes == [.timeline, .list])
        state.select(.section(.calendar))
        #expect(state.availableModes.isEmpty)
    }

    @Test func aFolderListsItsOwnNotes() {
        var state = state()
        state.select(.folder("f1"))
        #expect(state.listRows.map(\.itemID) == ["n1"])
        #expect(state.title == "Clients")
        state.select(.folder("f0"))
        #expect(state.content == .libraryEmpty)
        #expect(state.emptyCopy.title == "This folder is empty")
    }

    @Test func aTagListsDescendants() {
        var state = state()
        state.select(.tag("project"))
        #expect(state.listRows.map(\.itemID) == ["n2"])
        #expect(state.title == "#project")
    }

    @Test func copyFollowsRowOrder() {
        var state = state(.shipping)
        state.selection = ["dictation:d2", "dictation:d1"]
        #expect(state.selectedDictationIDs == ["d1", "d2"])
        state.listSort = ListSort(key: .created, ascending: true)
        state.setMode(.list)
        #expect(state.selectedDictationIDs == ["d2", "d1"])
    }

    @Test func paletteTargets() {
        var state = state(.shipping)
        state.overlay = .palette
        #expect(state.run(.command(.goTo(.dictations))) == nil)
        #expect(state.destination == .section(.dictations))
        #expect(state.overlay == nil)
        #expect(state.run(.search("pricing")) == nil)
        #expect(state.lens.query == "pricing")
        #expect(state.isSearching)
        #expect(state.run(.command(.openSettings)) == .openSettings)
        let before = state.focusSearchRequest
        _ = state.run(.command(.searchLibrary))
        #expect(state.focusSearchRequest == before + 1)
    }

    /// The palette's period commands are the Calendar section's (add-calendar-views D20); Home pages nothing.
    @Test func periodCommandsGoToTheCalendar() {
        var state = state(.shipping)
        state.select(.section(.calendar))
        #expect(state.run(.command(.previousPeriod)) == .calendar(.previousPeriod))
        #expect(state.run(.command(.today)) == .calendar(.today))
        #expect(state.lens.range == nil)
    }

    @Test func showCalendarNoticeSelectsTheSection() {
        var state = state(.shipping)
        state.notice = .calendarMoved
        #expect(state.notice?.action == .showCalendar)
        #expect(state.notice?.text == "Calendar has its own place in the sidebar.")
    }

    @Test func alertCopy() {
        var state = state()
        state.trash = [
            LibraryTrashItem(
                id: "x", title: "Q1 planning", trashedAt: now, eraseAt: now.addingTimeInterval(86_400 * 30))
        ]
        let folder = state.copy(for: .deleteFolder(id: "f1"))
        #expect(folder.title == "Delete the folder 'Clients'?")
        #expect(folder.message == "Its notes move to 'Work'.")
        #expect(!folder.isDestructive)
        #expect(state.copy(for: .deleteFolder(id: "f0")).message == "Its notes move to the top level.")
        #expect(state.copy(for: .deleteNow(id: "x")).title == "Delete 'Q1 planning' now?")
        #expect(state.copy(for: .deleteNow(id: "x")).isDestructive)
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 note now?")
    }

    @Test func footer() {
        #expect(LibraryFooter(modelName: "Parakeet Ultra").subtitle == "On this Mac")
        #expect(LibraryFooter().title == "Get a speech model")
        #expect(LibraryFooter().subtitle == nil)
    }

    @Test func organizationRules() {
        let siblings = [LibraryFolder(id: "a", name: "Work")]
        #expect(
            OrganizationRules.folderNameError("work", siblings: siblings)
                == "A folder named 'work' already exists here.")
        #expect(OrganizationRules.folderNameError("work", siblings: siblings, except: "a") == nil)
        #expect(OrganizationRules.folderNameError("a/b", siblings: []) == "Folder names can't contain /.")
        #expect(!OrganizationRules.canUseFolderName("  ", siblings: []))
        #expect(OrganizationRules.tagError("#Project/Halo") == nil)
        #expect(OrganizationRules.tagError("2026") == "A tag needs at least one letter.")
        #expect(OrganizationRules.tagError("a b") == "Tags use letters, digits, _ and -, with / between levels.")
        let tags = [LibraryTag(id: "1", path: "work"), LibraryTag(id: "2", path: "home")]
        #expect(
            OrganizationRules.renameTagError("Work", tags: tags, except: "2") == "A tag named 'work' already exists.")
        // `project` to `work` would turn `project/halo` into `work/halo`, which another tag holds.
        let nested = [
            LibraryTag(id: "p", path: "project"), LibraryTag(id: "ph", path: "project/halo"),
            LibraryTag(id: "wh", path: "work/halo"),
        ]
        #expect(
            OrganizationRules.renameTagError("work", tags: nested, except: "p")
                == "A tag named 'work/halo' already exists.")
        #expect(OrganizationRules.renameTagError("home", tags: nested, except: "p") == nil)
        #expect(OrganizationRules.renameTagError("Project", tags: nested, except: "p") == nil)
        let notice = LibraryWindowState().copy(for: .changeNotMade("Reason."))
        #expect(notice.title == "This change wasn't made")
        #expect(notice.confirm == "OK")
        #expect(LibraryAlert.changeNotMade("Reason.").isNotice)
    }

    @Test func loadingDrawsNothingThenSkeleton() {
        var state = state(.shipping)
        state.load = .loading
        #expect(state.body(elapsed: 0) == .blank)
        #expect(state.body(elapsed: 0.3) == .skeleton)
        state.load = .unavailable
        if case .unavailable(let copy) = state.body(elapsed: 0) {
            #expect(copy.title == "Couldn't open your library")
        } else {
            Issue.record("expected the unavailable state")
        }
    }

    @Test func subtitleCountsShownItems() {
        var state = state(.shipping)
        #expect(state.subtitle == "2 dictations")
        state.select(.section(.dictations))
        #expect(state.subtitle == "2 dictations")
        #expect(self.state().subtitle == "4 items")
        state.load = .loading
        #expect(state.subtitle.isEmpty)
        state.load = .unavailable
        #expect(state.subtitle.isEmpty)
    }

    /// While a query is active the subtitle counts its matches, capped groups in full, not the collection (D9).
    @Test func subtitleCountsResultsWhileSearching() {
        var state = state(.shipping)
        state.lens.query = "pricing"
        #expect(state.subtitle.isEmpty)
        let hit = SearchHitValue(id: "d1", kind: .dictation, title: "Send it", createdAt: now, excerpt: nil)
        state.search = SearchResultsState(
            query: "pricing", groups: [SearchGroupValue(kind: .dictation, hits: [hit], total: 1_204)], problems: [],
            section: .home, registry: .shipping, kinds: [.dictation], range: nil, calendar: calendar, now: now)
        #expect(state.subtitle == "1,204 results")
        #expect(state.showsSearchResults)
        // A library that could not be read shows why, with Try Again, even while a query is typed (D20).
        state.load = .unavailable
        #expect(!state.showsSearchResults)
        if case .unavailable = state.body(elapsed: .infinity) {
        } else {
            Issue.record("expected the unavailable body")
        }
    }

    /// An item whose section has an owner opens in that section from Home, so Back returns to the owner's list
    /// (D18); without an owner it pushes where it is.
    @Test func anOwnedItemOpensInItsSection() {
        var state = state(.shipping)
        state.open(.item(.dictation, "d1"))
        #expect(state.destination == .section(.home))
        #expect(state.path == [.item(.dictation, "d1")])

        state = self.state(.shipping)
        state.ownedSections = [.dictations]
        state.selection = ["dictation:d2"]
        state.open(.item(.dictation, "d1"))
        #expect(state.destination == .section(.dictations))
        #expect(state.path == [.item(.dictation, "d1")])
        state.open(.item(.dictation, "d2"))
        #expect(state.path == [.item(.dictation, "d1"), .item(.dictation, "d2")])
    }

    @Test func homeTimelineAndSearchDictationsOpenOverHome() {
        var state = state(.shipping)
        state.ownedSections = [.dictations]
        state.setMode(.timeline)
        state.selection = ["dictation:d1"]
        let route = LibraryRoute.item(.dictation, "d1")

        state.openRow(route)
        state.openRow(route)
        #expect(state.path == [route])
        #expect(state.destination == .section(.home))

        state.back()
        #expect(state.path.isEmpty)
        #expect(state.selection == ["dictation:d1"])

        state.lens.query = "demo"
        state.openRow(route)
        #expect(state.destination == .section(.home))
        #expect(state.path == [route])

        state.openRow(.item(.dictation, "d2"))
        #expect(state.path == [route])

        state.back()
        #expect(state.path.isEmpty)
        #expect(state.lens.query == "demo")
        #expect(state.selection == ["dictation:d1"])
    }

    /// An owned section offers its section's modes (DESIGN.md: Dictations has Timeline and List), the owner's root
    /// being its Timeline, and its count is the rows the owner reports inside the Lens range (D3, D18).
    @Test func anOwnedSectionRootHasItsModesAndTheLens() {
        var state = state(.shipping)
        state.ownedSections = [.dictations]
        state.lens.range = DateInterval(start: now.addingTimeInterval(-60), end: now)
        #expect(state.subtitle == "1 dictation")
        state.select(.section(.dictations))
        #expect(state.availableModes == [.timeline, .list])
        #expect(
            PaletteCommand.available(in: state.paletteContext).contains {
                if case .viewAs(.list) = $0 { true } else { false }
            })
        // The owner lists one row in the range; the library holds two dictations in all.
        state.ownerRowDates = [.dictations: [now.addingTimeInterval(-30), now.addingTimeInterval(-3_600)]]
        #expect(state.subtitle == "1 dictation")
        state.lens.range = nil
        #expect(state.subtitle == "2 dictations")
        state.ownerRowDates = [.dictations: []]
        #expect(state.subtitle == "")
        // List draws the library's table, so it counts the library.
        state.setMode(.list)
        #expect(state.modes[.dictations] == .list)
        #expect(state.subtitle == "2 dictations")
    }

    /// Home's header names the key and this calendar week's dictations and time spoken.
    @Test func homeHeaderCountsThisWeek() {
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(
                id: "d1", title: "Dictation", createdAt: now.addingTimeInterval(-60), kind: .dictation,
                audioMilliseconds: 12_000),
            LibraryItem(
                id: "d2", title: "Dictation", createdAt: now.addingTimeInterval(-3_600), kind: .dictation,
                audioMilliseconds: 50_000),
            // Two weeks earlier: not this week.
            LibraryItem(
                id: "d3", title: "Dictation", createdAt: now.addingTimeInterval(-14 * 24 * 3_600), kind: .dictation,
                audioMilliseconds: 9_000),
        ])
        var state = state(.shipping, snapshot: snapshot)
        state.dictationKeyName = "Right Option"
        let header = state.homeHeader
        #expect(header?.keyName == "Right Option")
        #expect(header?.week == "2 dictations \u{00B7} 1:02")
        #expect(
            header?.accessibilityLabel
                == "Hold Right Option to dictate in any app. This week: 2 dictations, 1 minute 2 seconds spoken.")
        state.lens.range = DateInterval(start: now.addingTimeInterval(-60), end: now)
        #expect(state.homeHeader == nil)
        state.lens.range = nil
        state.setMode(.list)
        #expect(state.homeHeader == nil)
        state.setMode(.timeline)
        state.select(.section(.dictations))
        #expect(state.homeHeader == nil)
    }
}
