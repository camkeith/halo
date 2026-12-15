import Foundation
import Testing

@testable import HaloUI

@Suite struct CommandOverlayTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func planRanking() {
        let matcher = TitleMatcher([
            TitleCandidate(id: "a", title: "Quarterly plan", createdAt: base),
            TitleCandidate(id: "b", title: "Q1 planning", createdAt: base),
            TitleCandidate(id: "c", title: "Plan", createdAt: base),
            TitleCandidate(id: "d", title: "Shopping", createdAt: base),
        ])
        #expect(matcher.rank("plan").map(\.title) == ["Plan", "Q1 planning", "Quarterly plan"])
        #expect(TitleMatcher.score("plan", in: "Plan") == 14)
        #expect(TitleMatcher.score("plan", in: "Q1 planning") == 9)
        #expect(TitleMatcher.score("xyz", in: "Plan") == nil)
    }

    @Test func tiesGoToShorterThenNewerThenID() {
        let matcher = TitleMatcher([
            TitleCandidate(id: "b", title: "Alpha", createdAt: base),
            TitleCandidate(id: "a", title: "Alpha", createdAt: base),
            TitleCandidate(id: "c", title: "Alpha", createdAt: base.addingTimeInterval(60)),
            TitleCandidate(id: "d", title: "Alphabet", createdAt: base.addingTimeInterval(120)),
        ])
        #expect(matcher.rank("alp").map(\.id) == ["c", "a", "b", "d"])
    }

    @Test func limitKeepsTheSameOrderAsTheFullRanking() {
        let words = ["plan", "pricing", "review", "notes", "draft", "Café", "retro"]
        let candidates = (0..<300).map { index in
            TitleCandidate(
                id: "\(index)", title: "\(words[index % 7]) \(words[(index / 7) % 7]) \(index % 11)",
                createdAt: base.addingTimeInterval(Double(index % 13)))
        }
        let matcher = TitleMatcher(candidates)
        for query in ["", "p", "pr re", "cafe", "notes 1", "zzz"] {
            let full = matcher.rank(query)
            #expect(matcher.rank(query, limit: 10) == Array(full.prefix(10)), "query \(query)")
        }
    }

    @Test func diacriticsFold() {
        let snapshot = LibrarySnapshot(notes: [LibraryItem(id: "n", title: "Café notes", createdAt: base)])
        var state = palette(LibraryTestSupport.fixtureRegistry, snapshot: snapshot)
        state.setText("cafe")
        #expect(state.rows.contains { $0.target == .item(.note, "n") && $0.title == "Café notes" })
    }

    /// The prompt promises titles only when a titled kind is visible.
    @Test func promptNamesTitlesOnlyWhenTitledKindsShip() {
        #expect(palette(LibrarySectionRegistry(shipped: [.home, .dictations])).prompt == "Type a command or search")
        #expect(palette(.shipping).prompt == "Type a command or a title")
        #expect(palette(LibraryTestSupport.fixtureRegistry).prompt == "Type a command or a title")
    }

    @Test func dictReturnSelectsDictationsAndCloses() {
        var state = palette(.shipping)
        state.setText("dict")
        #expect(state.rows.first?.target == .command(.goTo(.dictations)))
        #expect(state.rows.first?.hint == "⌘4")
        #expect(state.handle(.returnKey) == .run(.command(.goTo(.dictations))))
        #expect(!state.isOpen)
    }

    @Test func shippingPaletteOffersNoUnavailableCommand() {
        let state = palette(.shipping)
        let titles = state.rows.map(\.title)
        #expect(
            titles == [
                "Go to Home", "Go to Ask", "Go to Meetings", "Go to Dictations", "View as Timeline", "View as List",
                "View as Calendar", "Search Library", "Record Meeting", "Open Settings", "Halo Diagnostics", "New Chat",
                "Quick Ask",
            ])
        for forbidden in [
            "Go to Notes", "View as Board", "View as Graph", "Show Trash", "New Folder…", "Paste Last Transcript",
            "Copy Last Transcript", "Stop All",
        ] {
            #expect(!titles.contains(forbidden))
        }
        #expect(
            state.rows.map(\.hint) == [
                "⌘1", "⌘2", "⌘3", "⌘4", "⌥⌘1", "⌥⌘2", "⌥⌘3", "⇧⌘F", nil, "⌘,", nil, "⌥⌘N", nil,
            ])
    }

    /// Record Meeting shows the recorded chord, and turns into Stop Recording Meeting while one records (D18).
    @Test func recordMeetingFollowsTheRecording() {
        var context = PaletteContext(registry: .shipping, section: .meetings, mode: .timeline, recordMeetingHint: "⌥⌘R")
        let catalog = OverlayCatalog(snapshot: .empty, registry: .shipping)
        let record = CommandOverlayState(mode: .palette, context: context, catalog: catalog)
        #expect(record.rows.first { $0.target == .command(.recordMeeting) }?.hint == "⌥⌘R")
        context.meetingOpen = true
        let stop = CommandOverlayState(mode: .palette, context: context, catalog: catalog)
        #expect(stop.rows.map(\.title).contains("Stop Recording Meeting"))
        #expect(!stop.rows.map(\.title).contains("Record Meeting"))
    }

    @Test func copyLastTranscriptFollowsTheLastTranscript() {
        let without = palette(.shipping)
        #expect(!without.rows.contains { $0.target == .command(.copyLastTranscript) })
        let context = PaletteContext(
            registry: .shipping, section: .home, mode: .timeline, hasLastTranscript: true,
            copyLastTranscriptHint: "⌃⌘C")
        let with = CommandOverlayState(
            mode: .palette, context: context, catalog: OverlayCatalog(snapshot: .empty, registry: .shipping))
        let row = with.rows.first { $0.target == .command(.copyLastTranscript) }
        #expect(row?.hint == "⌃⌘C")
        let unrecorded = CommandOverlayState(
            mode: .palette,
            context: PaletteContext(registry: .shipping, section: .home, mode: .timeline, hasLastTranscript: true),
            catalog: OverlayCatalog(snapshot: .empty, registry: .shipping))
        #expect(unrecorded.rows.first { $0.target == .command(.copyLastTranscript) }?.hint == nil)
    }

    @Test func calendarCommandsOnlyInCalendar() {
        let calendar = CommandOverlayState(
            mode: .palette, context: PaletteContext(registry: .shipping, section: .home, mode: .calendar),
            catalog: OverlayCatalog(snapshot: .empty, registry: .shipping))
        #expect(calendar.rows.map(\.title).contains("Previous Period"))
        #expect(calendar.rows.map(\.title).contains("Next Period"))
        #expect(!palette(.shipping).rows.map(\.title).contains("Previous Period"))
        let dictations = CommandOverlayState(
            mode: .palette, context: PaletteContext(registry: .shipping, section: .dictations, mode: .timeline),
            catalog: OverlayCatalog(snapshot: .empty, registry: .shipping))
        #expect(!dictations.rows.map(\.title).contains("View as Calendar"))
    }

    /// Scroll to Now is offered only where the rail draws the now line (improve-timeline D9); Today stays a Calendar
    /// command.
    @Test func scrollToNowFollowsTheRail() {
        let now = LibraryTestSupport.now
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(id: "d", title: "Dictation", createdAt: now.addingTimeInterval(-60), preview: "Send it")
        ])
        func offered(_ state: LibraryWindowState) -> Bool {
            PaletteCommand.available(in: state.paletteContext).contains(.scrollToNow)
        }
        func today(_ state: LibraryWindowState) -> Bool {
            PaletteCommand.available(in: state.paletteContext).contains(.today)
        }
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        var state = LibraryWindowState(registry: .shipping, snapshot: snapshot, calendar: calendar, fixedNow: now)
        #expect(offered(state))
        #expect(!today(state))
        #expect(PaletteCommand.scrollToNow.title == "Scroll to Now")

        var past = state
        past.lens.range = DateInterval(start: now.addingTimeInterval(-3_600), end: now.addingTimeInterval(-30))
        #expect(!offered(past))
        var searching = state
        searching.lens.query = "send"
        #expect(!offered(searching))
        var owned = state
        owned.ownedSections = [.dictations]
        owned.select(.section(.dictations))
        #expect(!offered(owned))
        var filtered = state
        filtered.lens.range = DateInterval(start: now.addingTimeInterval(-30), end: now.addingTimeInterval(3_600))
        #expect(filtered.body(elapsed: .infinity) != .items)
        #expect(!offered(filtered))
        let empty = LibraryWindowState(registry: .shipping, calendar: calendar, fixedNow: now)
        #expect(!offered(empty))

        var calendarMode = state
        calendarMode.setMode(.calendar)
        #expect(today(calendarMode))
        #expect(!offered(calendarMode))

        state.overlay = .palette
        #expect(state.run(.command(.scrollToNow)) == nil)
        #expect(state.scrollToNowRequest == 1)
        #expect(state.lens.range == nil)
        #expect(state.overlay == nil)
    }

    @Test func downTwiceSelectsTheThirdRowAndEscapeCloses() {
        var state = palette(.shipping)
        #expect(state.selection == 0)
        #expect(state.handle(.down) == .none)
        #expect(state.handle(.down) == .none)
        #expect(state.selection == 2)
        #expect(state.selectedRow == state.rows[2])
        #expect(state.handle(.up) == .none)
        #expect(state.selection == 1)
        #expect(state.handle(.escape) == .close)
        #expect(!state.isOpen)
        #expect(state.handle(.returnKey) == .none)
    }

    @Test func searchRowSearchesForTheText() {
        var state = palette(LibrarySectionRegistry(shipped: [.home, .dictations]))
        state.setText("pricing")
        #expect(state.rows.last?.title == "Search for 'pricing'")
        #expect(state.rows.last?.target == .search("pricing"))
        while state.selectedRow != state.rows.last { _ = state.handle(.down) }
        #expect(state.handle(.returnKey) == .run(.search("pricing")))
    }

    /// With Ask shipped the last row asks Halo, after Search for (add-ask D16).
    @Test func lastRowAsksHalo() {
        var state = palette(.shipping)
        state.setText("pricing")
        #expect(state.rows.suffix(2).map(\.target) == [.search("pricing"), .ask("pricing")])
        #expect(state.rows.last?.title == "Ask Halo \u{201C}pricing\u{201D}")
        while state.selectedRow != state.rows.last { _ = state.handle(.down) }
        #expect(state.handle(.returnKey) == .run(.ask("pricing")))
        var window = LibraryWindowState(registry: .shipping, snapshot: .empty)
        #expect(window.run(.ask("pricing")) == .ask("pricing"))
        #expect(window.run(.command(.newChat)) == .newChat)
        #expect(window.run(.command(.quickAsk)) == .quickAsk)
        #expect(window.run(.command(.stopAllReplies)) == .stopAllReplies)
    }

    @Test func askRowsFollowTheRegistryAndWork() {
        let off = palette(LibrarySectionRegistry(shipped: [.home, .dictations]))
        #expect(!off.rows.contains { [.command(.newChat), .command(.quickAsk)].contains($0.target) })
        let idle = palette(.shipping)
        #expect(!idle.rows.contains { $0.target == .command(.stopAllReplies) })
        let working = CommandOverlayState(
            mode: .palette,
            context: PaletteContext(
                registry: .shipping, section: .home, mode: .timeline, askWorking: true, quickAskHint: "⌃⌘K"),
            catalog: OverlayCatalog(snapshot: .empty, registry: .shipping))
        #expect(working.rows.contains { $0.target == .command(.stopAllReplies) && $0.title == "Stop All" })
        #expect(working.rows.first { $0.target == .command(.quickAsk) }?.hint == "⌃⌘K")
    }

    @Test func hiddenKindsAndDictationsAreNotListed() {
        let snapshot = LibrarySnapshot(
            notes: [LibraryItem(id: "n", title: "Pricing plan", createdAt: base)],
            dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: base, preview: "Pricing call")])
        var state = palette(.shipping, snapshot: snapshot)
        state.setText("pricing")
        #expect(state.rows.map(\.target) == [.search("pricing"), .ask("pricing")])
    }

    @Test func switcherListsNotesFoldersAndTags() {
        let snapshot = LibrarySnapshot(
            notes: [LibraryItem(id: "n", title: "Work log", createdAt: base)],
            folders: [LibraryFolder(id: "f", name: "Work")],
            tags: [LibraryTag(id: "t", path: "work/review")])
        var state = CommandOverlayState(
            mode: .switcher,
            context: PaletteContext(registry: LibraryTestSupport.fixtureRegistry, section: .home, mode: .timeline),
            catalog: OverlayCatalog(snapshot: snapshot, registry: LibraryTestSupport.fixtureRegistry))
        state.setText("work")
        #expect(state.rows.map(\.target) == [.folder("f"), .item(.note, "n"), .tag("work/review")])
        #expect(!state.rows.contains { if case .command = $0.target { true } else { false } })
        #expect(!state.rows.contains { if case .search = $0.target { true } else { false } })
    }

    private func palette(_ registry: LibrarySectionRegistry, snapshot: LibrarySnapshot = .empty)
        -> CommandOverlayState
    {
        CommandOverlayState(
            mode: .palette, context: PaletteContext(registry: registry, section: .home, mode: .timeline),
            catalog: OverlayCatalog(snapshot: snapshot, registry: registry))
    }
}

@Suite struct TagTreeTests {
    @Test func impliedParent() {
        let tree = TagTree.build([LibraryTag(id: "t", path: "project/halo", noteCount: 2)])
        #expect(tree.count == 1)
        #expect(tree[0].name == "project" && tree[0].path == "project" && tree[0].tagID == nil)
        #expect(tree[0].children.map(\.name) == ["halo"])
        #expect(tree[0].children[0].tagID == "t")
        #expect(tree[0].children[0].noteCount == 2)
    }

    @Test func storedParentsAndSiblingsSortByName() {
        let tree = TagTree.build([
            LibraryTag(id: "a", path: "work/review"), LibraryTag(id: "b", path: "Work"),
            LibraryTag(id: "c", path: "archive"), LibraryTag(id: "d", path: "work/admin/2026"),
        ])
        #expect(tree.map(\.name) == ["archive", "Work"])
        let work = tree[1]
        #expect(work.tagID == "b")
        #expect(work.children.map(\.name) == ["admin", "review"])
        #expect(work.children[0].tagID == nil)
        #expect(work.children[0].children.map(\.path) == ["work/admin/2026"])
    }
}
