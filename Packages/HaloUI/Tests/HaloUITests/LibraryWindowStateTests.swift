import Foundation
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
        #expect(state.copy(for: .deleteNow(id: "x")).title == "Delete 'Q1 planning' now?")
        #expect(state.copy(for: .deleteNow(id: "x")).isDestructive)
        #expect(state.copy(for: .emptyTrash).title == "Erase 1 note now?")
    }

    @Test func footer() {
        #expect(LibraryFooter(modelName: "Parakeet Ultra").subtitle == "On this Mac")
        #expect(LibraryFooter().title == "Download a speech model")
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
        var state = state(LibraryTestSupport.dictationsOnly)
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

    /// An owner's section root draws its own view: no mode applies there, from the menu or the palette, and a range
    /// set on Home does not narrow its count (D3).
    @Test func anOwnedSectionRootHasNoModesAndNoRange() {
        var state = state(LibraryTestSupport.dictationsOnly)
        state.ownedSections = [.dictations]
        state.lens.range = DateInterval(start: now.addingTimeInterval(-60), end: now)
        #expect(state.subtitle == "1 dictation")
        state.select(.section(.dictations))
        #expect(state.availableModes.isEmpty)
        state.setMode(.list)
        #expect(state.modes[.dictations] == nil)
        #expect(
            !PaletteCommand.available(in: state.paletteContext).contains {
                if case .viewAs = $0 { true } else { false }
            })
        #expect(state.subtitle == "2 dictations")
    }
}
