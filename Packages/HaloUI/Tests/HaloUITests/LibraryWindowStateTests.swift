import Foundation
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
        #expect(state.availableModes == [.timeline, .list, .calendar])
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
        let timeline = state.timelineDays.flatMap(\.rows)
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
        #expect(state.selectedDictationIDs == ["d1", "d2"])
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

    @Test func calendarStepsMoveTheLensRange() {
        var state = state(.shipping)
        state.setMode(.calendar)
        state.stepCalendar(by: 1)
        let january = LibraryTestSupport.local(calendar, 2027, 1, 1, 0)
        #expect(state.lens.range?.start == january)
        state.calendarToday()
        #expect(state.lens.range?.start == LibraryTestSupport.local(calendar, 2026, 12, 1, 0))
        state.openDay(LibraryTestSupport.local(calendar, 2026, 12, 3))
        #expect(state.mode == .timeline)
        #expect(
            state.lens.range == calendar.dateInterval(of: .day, for: LibraryTestSupport.local(calendar, 2026, 12, 3)))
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
        #expect(state.copy(for: .deleteNow(rowID: "note:x")).title == "Delete 'Q1 planning' now?")
        #expect(state.copy(for: .deleteNow(rowID: "note:x")).isDestructive)
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 note now?")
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
        #expect(state.copy(for: .deleteNow(rowID: meeting)).title == "Delete 'Call' now?")
        #expect(state.copy(for: .deleteNow(rowID: note)).title == "Delete 'Notes' now?")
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
        // Home shows meetings and dictations, so it counts items.
        #expect(state.subtitle == "2 items")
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
        #expect(state.subtitle == "1 item")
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
