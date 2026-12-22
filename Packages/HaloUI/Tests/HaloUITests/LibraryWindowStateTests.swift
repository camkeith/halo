import Foundation
import HaloCore
import Testing

import struct SwiftUI.Binding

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
                LibraryItem(
                    id: "d1", title: "Dictation", createdAt: now.addingTimeInterval(-30), preview: "Send it",
                    hasCopyText: true),
                LibraryItem(
                    id: "d2", title: "Dictation", createdAt: now.addingTimeInterval(-90), preview: "Call Ana",
                    hasCopyText: true),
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
        #expect(state.timelineRail.rowIDs == ["dictation:first", "dictation:last"])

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
        #expect(state.timelineRail.rowIDs == ["dictation:first", "dictation:last"])

        state.setMode(.list)
        #expect(state.lens.rangePreset == .last7Days)
        #expect(state.listRows.map(\.itemID) == ["last", "first"])
        state.fixedNow = next
        #expect(state.listRows.map(\.itemID) == ["next", "last"])
        state.setMode(.timeline)
        #expect(state.timelineRail.rowIDs == ["dictation:last", "dictation:next"])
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
        #expect(state.mode == .overview)
        #expect(state.availableModes == [.overview, .timeline, .list])
        state.setMode(.timeline)
        #expect(state.mode == .timeline)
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

    @Test @MainActor func copyFollowsRowOrder() throws {
        var state = state(.shipping)
        let binding = Binding(get: { state }, set: { state = $0 })
        state.snapshot.dictations.append(LibraryItem(id: "audio", title: "Dictation", createdAt: now))
        var copied: [String] = []
        let actions = LibraryActions(copyDictations: { copied = $0 })
        let timeline = state.timelineRail.entries.compactMap { entry -> TimelineRow? in
            if case .row(let row, _) = entry.kind { return row }
            return nil
        }
        let audio = try #require(timeline.first { $0.itemID == "audio" })
        #expect(copyAction(audio.hasCopyText, id: audio.itemID, actions: actions) == nil)
        let row = try #require(state.listRows.first { $0.itemID == "d1" })
        let standalone = try #require(copyAction(row.hasCopyText, id: row.itemID, actions: actions))
        standalone()
        #expect(copied == ["d1"])
        #expect(state.selection.isEmpty)

        state.selection = ["dictation:audio"]
        #expect(copySelectionCommand(state: binding, actions: actions) == nil)
        #expect(state.copyableDictationIDs(in: state.orderedSelection).isEmpty)
        state.selection = ["dictation:d2", "dictation:audio", "dictation:d1"]
        // The Overview has no rows, so Copy acts on nothing there (add-home-dashboard D3).
        #expect(state.mode == .overview)
        #expect(state.selectedDictationIDs.isEmpty)
        state.setMode(.timeline)
        // The Timeline rail reads oldest first (improve-timeline D2).
        #expect(state.selectedDictationIDs == ["d2", "d1"])
        state.listSort = ListSort(key: .created, ascending: true)
        state.setMode(.list)
        #expect(state.selectedDictationIDs == ["d2", "d1"])
        let command = try #require(copySelectionCommand(state: binding, actions: actions))
        _ = command()
        #expect(copied == ["d2", "d1"])
        #expect(state.copyableDictationIDs(in: state.orderedSelection) == ["d2", "d1"])
        state.selection = ["dictation:d1"]
        _ = command()
        #expect(copied == ["d1"])
        copied.removeAll()
        state.selection = ["dictation:audio"]
        _ = command()
        #expect(copied.isEmpty)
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

    /// The palette's Record Meeting and Stop Recording Meeting carry the row's own intent, so a row listed before the
    /// meeting changed never undoes it (add-notch-meetings D8).
    @Test func recordAndStopRowsCarryTheirIntent() {
        var state = state(.shipping)
        #expect(state.run(.command(.recordMeeting)) == .meeting(stop: false))
        #expect(state.run(.command(.stopRecording)) == .meeting(stop: true))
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
        #expect(state.trashRows.map(\.id) == [LibraryWindowState.rowID(.note, "x")])
        let folder = state.copy(for: .deleteFolder(id: "f1"))
        #expect(folder.title == "Delete the folder 'Clients'?")
        #expect(folder.message == "Its notes move to 'Work'.")
        #expect(!folder.isDestructive)
        #expect(state.copy(for: .deleteFolder(id: "f0")).message == "Its notes move to the top level.")
        #expect(state.copy(for: .deleteNow(id: "x", kind: .note)).title == "Delete 'Q1 planning' now?")
        #expect(state.copy(for: .deleteNow(id: "x", kind: .note)).isDestructive)
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 note now?")
        state.trash.append(
            LibraryTrashItem(
                id: "d", title: "", trashedAt: now, eraseAt: now.addingTimeInterval(86_400), kind: .dictation))
        #expect(state.copy(for: .deleteNow(id: "d", kind: .dictation)).title == "Delete this dictation now?")
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 note and 1 dictation now?")
    }

    /// add-trash-everywhere D5: Delete Immediately says what is erased, by kind and count.
    @Test func deleteImmediatelyCopy() {
        let state = state()
        let one = state.copy(for: .deleteImmediately(rowIDs: ["dictation:a"]))
        #expect(one.title == "Delete this dictation immediately?")
        #expect(
            one.message
                == "Its text, its audio and its search entries are erased from this Mac now. This can't be undone.")
        #expect(one.confirm == "Delete Immediately")
        #expect(one.isDestructive)
        #expect(
            state.copy(for: .deleteImmediately(rowIDs: ["dictation:a", "dictation:b", "dictation:c"])).title
                == "Delete 3 dictations immediately?")
        let note = state.copy(for: .deleteImmediately(rowIDs: ["note:n1"]))
        #expect(note.title == "Delete 'Plan' immediately?")
        #expect(note.message == "The note and its history are erased from this Mac now. This can't be undone.")
        #expect(
            state.copy(for: .deleteImmediately(rowIDs: ["note:n1", "dictation:a"])).title
                == "Delete 2 items immediately?")
        #expect(!LibraryAlert.deleteImmediately(rowIDs: []).isNotice)
    }

    /// add-trash-everywhere D6, D7: Trash rows by kind, the sidebar row only while it holds something, the notice.
    @Test func trashOfEveryKind() {
        var state = LibraryWindowState(registry: .shipping, fixedNow: now)
        #expect(state.registry.shipped.contains(.trash))
        #expect(!state.showsTrash)
        state.trash = [
            LibraryTrashItem(
                id: "a", title: "", trashedAt: now, eraseAt: now.addingTimeInterval(86_400 * 30), kind: .dictation),
            LibraryTrashItem(
                id: "b", title: "Call the bank", trashedAt: now.addingTimeInterval(-60),
                eraseAt: now.addingTimeInterval(86_400 * 2), kind: .dictation),
        ]
        #expect(state.showsTrash)
        let rows = state.trashRows
        #expect(rows.map(\.id) == ["dictation:a", "dictation:b"])
        #expect(rows.map(\.itemID) == ["a", "b"])
        #expect(rows[0].title == "Audio only")
        #expect(rows[1].accessibilityLabel.hasPrefix("Call the bank, Dictation, Trashed "))
        #expect(rows[1].erasedText == "Erased in 2 days")
        state.select(.section(.trash))
        #expect(state.subtitle == "2 dictations")
        state.selection = ["dictation:b"]
        #expect(state.selectedTrashIDs == ["dictation:b"])
        #expect(state.selectedDeletableRowIDs.isEmpty)
        state.trash = []
        // Emptied while shown: the row stays until the owner leaves.
        #expect(state.showsTrash)
        state.select(.section(.home))
        #expect(!state.showsTrash)

        #expect(LibraryUndoNotice.movedToTrash([.dictation], serial: 1).text == "Moved to Trash")
        #expect(
            LibraryUndoNotice.movedToTrash([.dictation, .dictation], serial: 2).text == "Moved 2 dictations to Trash")
        #expect(LibraryUndoNotice.movedToTrash([.note, .dictation], serial: 3).text == "Moved 2 items to Trash")
        #expect(LibraryUndoNotice.spoken == "Moved to Trash. Command-Z undoes it.")
    }

    @Test func trashEmptyCopyNamesTheKinds() {
        let shipping = EmptyStateCopy.section(.trash, registry: .shipping, keyName: "Fn")
        #expect(
            shipping.sentence
                == "Notes, meetings, chats and dictations you delete stay here for 30 days, then Halo erases them.")
        let notes = LibrarySectionRegistry(shipped: [.home, .notes, .dictations, .trash])
        #expect(
            EmptyStateCopy.section(.trash, registry: notes, keyName: "Fn").sentence
                == "Notes and dictations you delete stay here for 30 days, then Halo erases them.")
    }

    @Test func trashActionsDistinguishKindsWithTheSameIdentifier() {
        var state = LibraryWindowState(registry: .shipping, destination: .section(.trash))
        let id = "same:id"
        let note = LibraryWindowState.rowID(.note, id)
        let meeting = LibraryWindowState.rowID(.meeting, id)
        state.trash = [
            LibraryTrashItem(id: id, title: "Call", trashedAt: now, eraseAt: now, kind: .meeting),
            LibraryTrashItem(id: id, title: "Notes", trashedAt: now.addingTimeInterval(-1), eraseAt: now),
        ]
        #expect(state.trashRows.map(\.id) == [meeting, note])
        state.selection = [note, meeting]
        #expect(state.selectedTrashIDs == [meeting, note])
        #expect(state.copy(for: .deleteNow(id: id, kind: .meeting)).title == "Delete 'Call' now?")
        #expect(state.copy(for: .deleteNow(id: id, kind: .note)).title == "Delete 'Notes' now?")
        #expect(state.restorableTrashRows(in: [note, meeting]).map(\.id) == [meeting, note])
        state.trash.removeFirst()
        state.selection = [meeting, id]
        #expect(state.selectedTrashIDs.isEmpty)
    }

    /// Trash's subtitle counts what it holds: meetings, notes, or items for both (add-meeting-capture D16).
    @Test func trashSubtitleNamesItsKinds() {
        var state = LibraryWindowState(registry: .shipping, destination: .section(.trash))
        let erase = now.addingTimeInterval(86_400 * 30)
        state.trash = [
            LibraryTrashItem(id: "a", title: "Vendor call", trashedAt: now, eraseAt: erase, kind: .meeting),
            LibraryTrashItem(id: "b", title: "Meeting", trashedAt: now, eraseAt: erase, kind: .meeting),
        ]
        #expect(state.subtitle == "2 meetings")
        state.trash.append(LibraryTrashItem(id: "c", title: "Q1 planning", trashedAt: now, eraseAt: erase))
        #expect(state.subtitle == "3 items")
    }

    @MainActor @Test func graphTrashKeepsRevisionBoundSelectionAndConfirmation() throws {
        var state = LibraryWindowState(registry: .shipping, destination: .section(.trash))
        let person = LibraryTrashTarget.person(revision: "r1")
        let company = LibraryTrashTarget.company(revision: "r1")
        let erase = now.addingTimeInterval(86_400 * 30)
        state.trash = [
            LibraryTrashItem(id: "same", title: "Pat", trashedAt: now, eraseAt: erase, target: person),
            LibraryTrashItem(id: "same", title: "Oak", trashedAt: now, eraseAt: erase, target: company),
        ]
        let rows = state.trashRows
        let pat = try #require(rows.first { $0.target == person })
        let oak = try #require(rows.first { $0.target == company })
        #expect(pat.kind == nil && pat.target.ownerRevision == "r1")
        #expect(pat.id != oak.id)
        #expect(pat.accessibilityLabel.hasPrefix("Pat, Person,"))
        #expect(oak.accessibilityLabel.hasPrefix("Oak, Company,"))
        #expect(TrashView.restoreTitle(rows) == "Put Back")
        #expect(pat.deleteAlert == .deleteGraphIdentityNow(rowID: pat.id))
        #expect(state.copy(for: pat.deleteAlert).title == "Delete this person now?")
        #expect(state.copy(for: oak.deleteAlert).title == "Delete this company now?")
        state.alert = .emptyTrash
        #expect(state.canConfirm(.emptyTrash))
        #expect(!state.canConfirm(pat.deleteAlert))
        state.alert = pat.deleteAlert
        #expect(!state.canConfirm(.emptyTrash))
        #expect(state.canConfirm(pat.deleteAlert))
        state.trash.append(LibraryTrashItem(id: "same", title: "Memo", trashedAt: now, eraseAt: erase))
        #expect(Set(state.trashRows.map(\.id)) == [pat.id, oak.id, "note:same"])
        #expect(TrashView.restoreTitle(state.trashRows) == "Restore")
        #expect(state.subtitle == "3 items")
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 note, 1 person and 1 company now?")
        state.selection = [pat.id]
        state.trash[0].target = .person(revision: "r2")
        state.trash[0].title = "Patricia"
        #expect(state.selectedTrashIDs.isEmpty)
        #expect(!state.canConfirm(pat.deleteAlert))
        #expect(state.copy(for: pat.deleteAlert).title == "Delete this item now?")
        state.trash = [
            state.trash[0],
            LibraryTrashItem(
                id: "other", title: "Lee", trashedAt: now, eraseAt: erase, target: person),
        ]
        #expect(state.subtitle == "2 people")
    }

    @Test func sameIDTrashRowsKeepTheirKindForSelectionAndCopy() {
        var state = state(.shipping)
        let erase = now.addingTimeInterval(86_400 * 30)
        state.trash = [
            LibraryTrashItem(id: "same", title: "Note title", trashedAt: now, eraseAt: erase),
            LibraryTrashItem(id: "same", title: "Chat title", trashedAt: now, eraseAt: erase, kind: .chat),
        ]
        #expect(Set(state.trashRows.map(\.id)) == ["note:same", "chat:same"])
        #expect(state.restorableTrashRows(in: ["chat:same"]).map(\.title) == ["Chat title"])
        #expect(state.trashRows.first { $0.kind == .chat }?.accessibilityLabel.hasPrefix("Chat title, Chat,") == true)
        #expect(state.restorableTrashRows(in: ["chat:same", "note:same"]).isEmpty)
        let copy = state.copy(for: .deleteNow(id: "same", kind: .chat))
        #expect(copy.title == "Delete 'Chat title' now?")
        #expect(copy.message?.contains("attachments") == true)
        #expect(state.allowsEmptyTrash)
    }

    /// Empty Trash is offered in the shipping build with chats in Trash, and counts by kind (add-ask D58).
    @Test func emptyTrashCountsChatsAndNotesByKind() {
        var state = state(.shipping)
        #expect(!state.allowsEmptyTrash)
        let erase = now.addingTimeInterval(86_400 * 30)
        let chats = (1...3).map {
            LibraryTrashItem(id: "c\($0)", title: "Chat \($0)", trashedAt: now, eraseAt: erase, kind: .chat)
        }
        state.trash = chats
        state.select(.section(.trash))
        #expect(state.destination == .section(.trash))
        #expect(state.allowsEmptyTrash)
        var copy = state.copy(for: .emptyTrash)
        #expect(copy.title == "Erase 3 chats now?")
        #expect(
            copy.message
                == "This deletes the chats, their messages, replies and unshared attachments. This can't be undone.")
        #expect(copy.confirm == "Empty Trash" && copy.isDestructive)
        #expect(state.subtitle == "3 chats")

        state.trash = [chats[0]]
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 chat now?")
        #expect(
            state.copy(for: .emptyTrash).message
                == "This deletes the chat, its messages, replies and unshared attachments. This can't be undone.")

        state.trash = chats + [LibraryTrashItem(id: "n1", title: "Note", trashedAt: now, eraseAt: erase)]
        copy = state.copy(for: .emptyTrash)
        #expect(copy.title == "Erase 3 chats and 1 note now?")
        #expect(copy.message?.hasSuffix("This can't be undone.") == true)
        #expect(state.subtitle == "4 items")

        state.trash.append(
            LibraryTrashItem(id: "d1", title: "Dictation", trashedAt: now, eraseAt: erase, kind: .dictation))
        #expect(state.copy(for: .emptyTrash).title == "Erase 3 chats, 1 note and 1 dictation now?")

        state.trash = [LibraryTrashItem(id: "n1", title: "Note", trashedAt: now, eraseAt: erase)]
        #expect(
            state.copy(for: .emptyTrash)
                == LibraryAlertCopy(
                    title: "Erase 1 note now?", message: "This can't be undone.", confirm: "Empty Trash",
                    isDestructive: true))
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
        // Home's Overview names the day instead of counting rows (add-home-dashboard D3).
        #expect(self.state(.shipping).subtitle == "Friday, December 4")
        var empty = self.state(.shipping)
        empty.snapshot = .empty
        #expect(empty.subtitle.isEmpty, "Like every collection, nothing over an empty library.")
        var shipping = self.state(.shipping)
        shipping.setMode(.timeline)
        // Home shows notes, meetings and dictations, so it counts items; with dictations alone it names them.
        #expect(shipping.subtitle == "4 items")
        var state = state(LibraryTestSupport.dictationsOnly)
        state.setMode(.timeline)
        #expect(state.subtitle == "2 dictations")
        state.select(.section(.dictations))
        #expect(state.subtitle == "2 dictations")
        var fixture = self.state()
        fixture.setMode(.timeline)
        #expect(fixture.subtitle == "4 items")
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
        func add(_ count: Int) {
            state.search?.addSimilar(
                (0..<count).map {
                    SearchHitValue(id: "s\($0)", kind: .note, title: "Close", createdAt: now, excerpt: nil)
                }, calendar: calendar)
        }
        add(3)
        #expect(state.subtitle == "1,204 results, 3 similar")
        // Items close in meaning are listed, so the count never says that there is nothing (add-context-retrieval D11).
        state.search = SearchResultsState(
            query: "pricing", groups: [], problems: [], section: .home, registry: .shipping, kinds: [.dictation],
            range: nil, calendar: calendar, now: now)
        #expect(state.subtitle == "0 results")
        add(1)
        #expect(state.subtitle == "No matches, 1 similar")
        #expect(state.showsSearchResults)
        // A library that could not be read shows why, with Try Again, even while a query is typed (D20).
        state.load = .unavailable
        #expect(!state.showsSearchResults)
        if case .unavailable = state.body(elapsed: .infinity) {
        } else {
            Issue.record("expected the unavailable body")
        }
    }

    /// An owner that searches its own items (Calendar) reports its own result count while a query is active, never
    /// the library's count of matches in a collection it does not show; with no query its period line returns.
    @Test func anOwnerThatSearchesItselfCountsItsOwnResults() {
        var state = state(.shipping)
        state.ownedSections = [.dictations, .calendar]
        state.select(.section(.calendar))
        state.ownerSubtitles[.calendar] = "21 events this week"
        #expect(state.subtitle == "21 events this week")
        state.lens.query = "review"
        state.search = SearchResultsState(
            query: "review", groups: [], problems: [], section: .calendar, registry: .shipping, kinds: [], range: nil,
            calendar: calendar, now: now)
        #expect(state.subtitle == "0 results", "Without the owner's count the library's own count shows.")
        state.ownerSearchSubtitles[.calendar] = ""
        #expect(state.subtitle.isEmpty, "Nothing while the owner's first answer is pending.")
        state.ownerSearchSubtitles[.calendar] = "3 results"
        #expect(state.subtitle == "3 results")
        state.lens.query = ""
        #expect(state.subtitle == "21 events this week")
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

    @Test func openingAChatSearchRowKeepsTheMatchedVersionUntilBack() {
        var state = state(.shipping)
        state.ownedSections = [.ask]
        state.lens.query = "demo"
        let hit = SearchHitValue(id: "c1", kind: .chat, title: "Chat", createdAt: now, excerpt: nil, versionID: "v1")
        state.search = SearchResultsState(
            query: "demo", groups: [SearchGroupValue(kind: .chat, hits: [hit], total: 1)], problems: [],
            section: .home, registry: state.registry, kinds: [.chat], range: nil, calendar: calendar, now: now)

        let route = LibraryRoute.item(.chat, "c1")
        state.openRow(route)
        state.openRow(.item(.chat, "c2"))
        #expect(state.destination == .section(.ask))
        #expect(state.path == [route])
        #expect(state.askSearchVersionID == "v1")

        state.back()
        #expect(state.path.isEmpty)
        #expect(state.askSearchVersionID == nil)
        #expect(state.showsSearchResults)
    }

    /// An owned section offers its section's modes (DESIGN.md: Dictations has Timeline and List), the owner's root
    /// being its Timeline, and its count is the rows the owner reports inside the Lens range (D3, D18).
    @Test func anOwnedSectionRootHasItsModesAndTheLens() {
        var state = state(LibraryTestSupport.dictationsOnly)
        state.ownedSections = [.dictations]
        state.setMode(.timeline)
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
        // The length carries its units, so it never reads as a clock time (add-home-dashboard D3).
        #expect(header?.week == "2 dictations \u{00B7} 1 min")
        #expect(
            header?.accessibilityLabel
                == "Hold Right Option to dictate in any app. This week: 2 dictations, 1 minute 2 seconds spoken.")
        state.dictationKeyName = nil
        let blocked = state.homeHeader
        #expect(blocked?.keyName == nil)
        #expect(blocked?.week == header?.week)
        #expect(
            blocked?.instructionText == "VoiceOver uses Control and Option. Choose another key in Dictation Settings.")
        #expect(
            blocked?.accessibilityLabel
                == "VoiceOver uses Control and Option. Choose another key in Dictation Settings. "
                + "This week: 2 dictations, 1 minute 2 seconds spoken.")
        state.dictationKeyName = "Right Option"
        #expect(state.homeHeader == header)

        // The Overview has no Lens and no kinds menu, so neither hides the header (add-home-dashboard D3).
        state.lens.range = DateInterval(start: now.addingTimeInterval(-60), end: now)
        #expect(state.homeHeader == header)
        state.lens.range = nil
        state.setMode(.list)
        #expect(state.homeHeader == nil)
        state.setMode(.overview)
        state.select(.section(.dictations))
        #expect(state.homeHeader == nil)
    }

    // MARK: Timeline rail (improve-timeline D2, D3, D9)

    /// `count` dictations one hour apart, the newest an hour before `now`.
    /// Home opens on its Overview, which lists nothing for the menus to act on and stays the root under an item
    /// opened from it, so the Timeline is never mounted behind that item (add-home-dashboard D3, D4).
    @Test func theOverviewStaysTheRootUnderAnOpenedItem() {
        var state = state()
        state.selection = ["dictation:d1"]
        #expect(state.mode == .overview && state.showsHomeOverview)
        #expect(state.visibleRowIDs.isEmpty && state.selectedDictationIDs.isEmpty)
        #expect(state.selectedDeletableRowIDs.isEmpty)
        #expect(state.subtitle == LibraryFormat.dayLabel(now, calendar: calendar))
        state.openRow(.item(.dictation, "d1"))
        #expect(state.path == [.item(.dictation, "d1")] && state.section == .home)
        #expect(state.showsHomeOverview)
        state.path = []
        state.lens.query = "Send"
        #expect(!state.showsHomeOverview && state.resultsAsTimeline)
        state.lens.query = ""
        state.setMode(.timeline)
        #expect(!state.showsHomeOverview && !state.visibleRowIDs.isEmpty)
    }

    private func hourly(_ count: Int) -> LibrarySnapshot {
        LibrarySnapshot(
            dictations: (1...count).map { index in
                LibraryItem(
                    id: "h\(index)", title: "Dictation", createdAt: now.addingTimeInterval(Double(-3_600 * index)),
                    preview: "Item \(index)")
            })
    }

    @Test func visibleRowsAreChronologicalOnlyInTheTimeline() {
        var state = state(LibraryTestSupport.dictationsOnly)
        // The Overview draws no rows at all (add-home-dashboard D3).
        #expect(state.visibleRowIDs.isEmpty)
        state.setMode(.timeline)
        #expect(state.visibleRowIDs == ["dictation:d2", "dictation:d1"])
        state.setMode(.list)
        #expect(state.visibleRowIDs == ["dictation:d1", "dictation:d2"])
        state.setMode(.timeline)
        state.lens.query = "send"
        let hit = SearchHitValue(id: "d1", kind: .dictation, title: "Send it", createdAt: now, excerpt: nil)
        let older = SearchHitValue(
            id: "d2", kind: .dictation, title: "Call Ana", createdAt: now.addingTimeInterval(-60), excerpt: nil)
        state.search = SearchResultsState(
            query: "send", groups: [SearchGroupValue(kind: .dictation, hits: [hit, older], total: 2)], problems: [],
            section: .home, registry: .shipping, kinds: [.dictation], range: nil, calendar: calendar, now: now)
        // Search results keep their newest-first order.
        #expect(state.visibleRowIDs == ["dictation:d1", "dictation:d2"])
    }

    @Test func loadingOlderGrowsTheLimitOnlyWhileOlderItemsRemain() {
        var state = state(.shipping, snapshot: hourly(300))
        #expect(state.timelinePageLimit == TimelineRail.pageSize)
        #expect(state.timelineRail.hasOlder)
        let firstPage = state.timelineRail.rowIDs.count
        #expect(firstPage >= TimelineRail.pageSize)
        state.loadOlderTimeline()
        #expect(state.timelinePageLimit == firstPage + TimelineRail.pageSize)
        #expect(!state.timelineRail.hasOlder)
        #expect(state.timelineRail.rowIDs.count == 300)
        state.loadOlderTimeline()
        #expect(state.timelinePageLimit == firstPage + TimelineRail.pageSize)
    }

    /// A page cut back to a long day (over one page, at most two) still grows: each load adds rows while older
    /// items remain, so paging never stalls at the top of the list.
    @Test func everyOlderPageAddsRowsPastALongDay() {
        let today = calendar.startOfDay(for: now)
        func item(_ id: String, _ date: Date) -> LibraryItem {
            LibraryItem(id: id, title: "Dictation", createdAt: date, kind: .dictation)
        }
        var items = (1...50).map { item("t\($0)", now.addingTimeInterval(Double(-10 * $0))) }
        let yesterday = today.addingTimeInterval(-86_400 + 3_600)
        items += (0..<390).map { item("y\($0)", yesterday.addingTimeInterval(Double(60 * $0))) }
        for day in 2...31 {
            let noon = today.addingTimeInterval(Double(-86_400 * day + 43_200))
            items += (0..<20).map { item("o\(day)-\($0)", noon.addingTimeInterval(Double(60 * $0))) }
        }
        var state = state(.shipping, snapshot: LibrarySnapshot(dictations: items))
        #expect(state.timelineRail.rowIDs.count == 440)
        var loads = 0
        while state.timelineRail.hasOlder {
            let before = state.timelineRail.rowIDs.count
            state.loadOlderTimeline()
            #expect(state.timelineRail.rowIDs.count > before, "load \(loads) added nothing")
            loads += 1
            if loads > 10 { break }
        }
        #expect(state.timelineRail.rowIDs.count == items.count)
    }

    @Test func theRailPositionResetsOnSectionLensTagsAndKinds() {
        func paged(_ change: (inout LibraryWindowState) -> Void) -> LibraryWindowState {
            var state = state(LibraryTestSupport.fixtureRegistry, snapshot: hourly(300))
            state.loadOlderTimeline()
            state.timelineTopID = "dictation:h150"
            #expect(state.timelinePageLimit > TimelineRail.pageSize)
            change(&state)
            return state
        }
        let changes: [(String, (inout LibraryWindowState) -> Void)] = [
            ("section", { $0.select(.section(.dictations)) }),
            ("range", { $0.lens.range = DateInterval(start: self.now.addingTimeInterval(-86_400), end: self.now) }),
            ("tags", { $0.lens.tagPaths = ["project"] }),
            ("kinds", { $0.kinds.choose(.kind(.dictation), in: .home) }),
        ]
        for (name, change) in changes {
            let state = paged(change)
            #expect(state.timelinePageLimit == TimelineRail.pageSize, "\(name)")
            #expect(state.timelineTopID == nil, "\(name)")
        }
        // Typing a query, selecting and opening keep the position for Back.
        let kept = paged { state in
            state.lens.query = "call"
            state.selection = ["dictation:h3"]
            state.open(.item(.dictation, "h3"))
        }
        #expect(kept.timelinePageLimit > TimelineRail.pageSize)
        #expect(kept.timelineTopID == "dictation:h150")
    }

    @Test func openingAnOwnedItemKeepsTheRecordedTopEntry() {
        var state = state(.shipping)
        state.ownedSections = [.dictations]
        state.timelineTopID = "dictation:d2"
        state.open(.item(.dictation, "d1"))
        #expect(state.destination == .section(.dictations))
        #expect(state.timelineTopID == "dictation:d2")
    }

    @Test func scrollingToNowBumpsTheRequestAndClearsTheTop() {
        var state = state(.shipping)
        state.timelineTopID = "dictation:d2"
        state.scrollTimelineToNow()
        #expect(state.scrollToNowRequest == 1)
        #expect(state.timelineTopID == nil)
        #expect(state.lens == .allTime)
    }

    @Test func theNowLineShowsOnlyOnALibraryRailWithNow() {
        var state = state(.shipping)
        // Home opens on the Overview, which has no rail and no now line.
        #expect(!state.timelineShowsNow)
        state.setMode(.timeline)
        #expect(state.timelineShowsNow)

        // A custom range that ended before now: rows, no now line.
        state.lens.range = DateInterval(start: now.addingTimeInterval(-3_600), end: now.addingTimeInterval(-45))
        #expect(state.body(elapsed: .infinity) == .items)
        #expect(!state.timelineShowsNow)
        state.lens.range = nil

        state.lens.query = "send"
        #expect(!state.timelineShowsNow)
        state.lens.query = ""

        state.setMode(.list)
        #expect(!state.timelineShowsNow)
        state.setMode(.timeline)

        // The Dictations section's root is its owner's list, not the rail.
        state.ownedSections = [.dictations]
        state.select(.section(.dictations))
        #expect(state.mode == .timeline)
        #expect(!state.timelineShowsNow)

        // Lens Today with only yesterday's items: filtered-empty.
        let yesterday = LibrarySnapshot(dictations: [
            LibraryItem(id: "y", title: "Dictation", createdAt: now.addingTimeInterval(-86_400), preview: "Old")
        ])
        var filtered = self.state(.shipping, snapshot: yesterday)
        filtered.setMode(.timeline)
        #expect(filtered.timelineShowsNow)
        filtered.lens.range = calendar.dateInterval(of: .day, for: now)
        #expect(!filtered.timelineShowsNow)

        #expect(!self.state(.shipping, snapshot: .empty).timelineShowsNow)
    }

    @Test func theRailRebuildsOnlyWhenItsInputsChange() {
        var state = state(.shipping, snapshot: hourly(300))
        let built = state.railRevision
        state.selection = ["dictation:h1"]
        state.overlay = .palette
        state.lens.query = "item"
        state.lens.query = ""
        state.isLive = true
        state.reduceMotion = true
        state.arrivals = ["h1"]
        state.railSeenThrough = now
        state.copied = ["dictation:h1"]
        state.scrollTimelineToNow()
        #expect(state.railRevision == built)

        var revision = state.railRevision
        state.lens.range = DateInterval(start: now.addingTimeInterval(-86_400), end: now.addingTimeInterval(60))
        #expect(state.railRevision > revision)
        revision = state.railRevision
        state.lens.range = nil
        #expect(state.railRevision > revision)
        revision = state.railRevision
        state.loadOlderTimeline()
        #expect(state.railRevision > revision)

        var kinds = self.state(LibraryTestSupport.fixtureRegistry)
        revision = kinds.railRevision
        kinds.kinds.choose(.kind(.note), in: .home)
        #expect(kinds.railRevision > revision)
        #expect(kinds.timelineRail.rowIDs == ["note:n2", "note:n1"])

        // The clock moves the rail when no fixed instant is set.
        var clocked = LibraryWindowState(registry: .shipping, snapshot: fixture, calendar: calendar, clock: now)
        revision = clocked.railRevision
        clocked.clock = now.addingTimeInterval(60)
        #expect(clocked.railRevision > revision)
        #expect(clocked.now == now.addingTimeInterval(60))
        revision = clocked.railRevision
        clocked.clock = now.addingTimeInterval(60)
        #expect(clocked.railRevision == revision)
    }
}
