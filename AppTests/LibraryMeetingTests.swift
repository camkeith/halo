import AppKit
import Foundation
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo

/// Meetings in the main window (add-meeting-capture D16, task 10.6) over a temporary store: the owner seam pushes the
/// meeting page once the library opens meetings, the empty state's Record Now, meetings in the lists, search and
/// Trash, the page's renames with Undo, Delete, and a 3,000-segment meeting that builds only the rows near the
/// visible range.
@MainActor @Suite(.serialized) struct LibraryMeetingTests {
    private final class Changes {
        var count = 0
    }

    private func context(_ store: LocalStore, changes: Changes = Changes()) -> MeetingPageContext {
        MeetingPageContext(
            store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
            downloadEchoModel: {}, openMeetingAudio: {}, onChanged: { changes.count += 1 })
    }

    private func meeting(_ store: LocalStore, title: String? = "Weekly sync", said: String? = nil) async throws
        -> String
    {
        let id = try await store.createMeeting(
            createdAt: Date(), title: title, sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        if let said {
            try await store.insertLiveSegments(
                meetingID: id, track: .others, segments: [MeetingSegmentDraft(startMs: 0, endMs: 1_800, text: said)],
                onSpeakers: false)
        }
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 60_000, autoStopReason: nil)
        return id
    }

    private func library(_ store: LocalStore) async -> LibraryWindowModel {
        let model = LibraryWindowModel(store: store, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        return model
    }

    // MARK: The seam and the lists

    @Test func theMeetingPageIsPushedOnceTheLibraryOpensMeetings() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let model = await library(temporary.store)
        let owner = LibraryOwnerViews.make(library: model, dictations: nil)
        #expect(owner(.item(.meeting, "m")) == nil)
        model.meetingPages = context(temporary.store)
        #expect(owner(.item(.meeting, "m")) != nil)
        // The Meetings section root is the library's own list.
        #expect(owner(.section(.meetings)) == nil)
        #expect(!LibraryOwnerViews.sections.contains(.meetings))

        model.showMeeting("m")
        #expect(model.state.destination == .section(.meetings))
        #expect(model.state.path == [.item(.meeting, "m")])
    }

    @Test func recordNowStartsAMeeting() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        var recorded = 0
        model.host.recordMeeting = { recorded += 1 }
        model.makeActions().recordMeeting()
        #expect(recorded == 1)
        let empty = EmptyStateCopy.section(.meetings, registry: .shipping, keyName: "Fn")
        #expect(empty.action == .recordMeeting)
        #expect(empty.action?.title == "Record Now")
    }

    @Test func meetingsAreListedSearchedAndTrashed() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, said: "the quarterly invoice is late")
        let model = await library(store)
        #expect(model.state.snapshot.meetings.map(\.id) == [id])

        // Search finds the meeting by what was said.
        model.state.lens.query = "quarterly"
        #expect(await eventually { model.state.search?.groups.flatMap(\.rows).map(\.itemID) == [id] })
        model.state.lens.query = ""

        // Trash lists it as a meeting; Restore brings it back with Undo.
        try await store.trashMeeting(id: id, at: Date())
        await model.reload()
        #expect(model.state.snapshot.meetings.isEmpty)
        #expect(model.state.trash.map(\.kind) == [.meeting])
        let undo = UndoManager()
        model.undoManager = { undo }
        model.makeActions().restore([id])
        #expect(await eventually { model.state.snapshot.meetings.map(\.id) == [id] })
        #expect(model.state.trash.isEmpty)
        #expect(undo.canUndo)
        undo.undo()
        #expect(await eventually { model.state.trash.map(\.id) == [id] })
        #expect(model.state.snapshot.meetings.isEmpty)
        #expect(undo.canRedo)
        undo.redo()
        #expect(await eventually { model.state.snapshot.meetings.map(\.id) == [id] })

        // Delete Now erases it.
        try await store.trashMeeting(id: id, at: Date())
        await model.reload()
        model.makeActions().deleteNow(id)
        #expect(await until { (try? await store.meeting(id: id)) == nil })
    }

    // MARK: The page

    @Test func renameAndUndoThroughTheWindowsUndoManager() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let changes = Changes()
        let model = MeetingPageModel(id: id, context: context(store, changes: changes))
        let undo = UndoManager()
        model.undoManager = undo
        await model.refresh()
        await model.rename("Planning")
        #expect(try await store.meeting(id: id)?.title == "Planning")
        #expect(changes.count == 1)
        #expect(undo.canUndo)
        #expect(undo.undoActionName == "Rename Meeting")
        undo.undo()
        #expect(await until { (try? await store.meeting(id: id))?.title == "Weekly sync" })
        #expect(await eventually { model.state?.title == "Weekly sync" })
        #expect(undo.canRedo)
        undo.redo()
        #expect(await until { (try? await store.meeting(id: id))?.title == "Planning" })

        await model.renameCallAudio("Dana")
        #expect(try await store.meeting(id: id)?.speakerOthers == "Dana")
        undo.undo()
        #expect(await until { (try? await store.meeting(id: id))?.speakerOthers == nil })
    }

    @Test func deleteTrashesTheMeetingAndPopsThePage() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let changes = Changes()
        let model = MeetingPageModel(id: id, context: context(store, changes: changes))
        var popped = 0
        model.onDeleted = { _ in popped += 1 }
        await model.refresh()
        await model.delete()
        #expect(popped == 1)
        #expect(changes.count == 1)
        #expect(try await store.meeting(id: id)?.trashedAt != nil)
        #expect(try await store.libraryRows(.meeting).isEmpty)
    }

    @Test func undoDeleteRestoresTheMeetingAfterThePageIsGone() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, said: "the quarterly invoice is late")
        let model = await library(store)
        let undo = UndoManager()
        model.undoManager = { undo }
        model.showMeeting(id)
        var page: MeetingPageModel? = MeetingPageModel(id: id, context: context(store))
        page?.connectDeletion(to: model)
        await page?.delete()
        page = nil
        #expect(model.state.path.isEmpty)
        #expect(try await store.trashRows().map(\.id) == [id])
        #expect(try await store.search(.meeting, query: "quarterly").isEmpty)
        // This fixture does not wire the app's onChanged library refresh. Observe the deletion before waiting
        // on the Undo reload, so the pre-delete snapshot cannot satisfy the restoration check.
        await model.reload()
        try #require(model.state.snapshot.meetings.isEmpty)
        #expect(undo.undoActionName == "Delete Meeting")
        undo.undo()
        try #require(await eventually { model.state.snapshot.meetings.map(\.id) == [id] })
        #expect(try await store.search(.meeting, query: "quarterly") == [id])
        #expect(undo.canRedo)
        undo.redo()
        #expect(await eventually { model.state.trash.map(\.id) == [id] })
    }

    /// Spec scenario "Long meeting": the first rows show within 500 ms and only the rows near the visible range are
    /// built, in the main window's item column.
    @Test func longMeetingShowsItsFirstRowsQuicklyAndBuildsOnlyVisibleRows() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: "All hands", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for (track, offset) in [(MeetingTrack.me, 0), (.others, 2_000)] {
            let drafts = (0..<1_500).map { index in
                MeetingSegmentDraft(
                    startMs: index * 4_000 + offset, endMs: index * 4_000 + offset + 1_800,
                    text: "Segment \(index) on \(track.rawValue) with a few more words to wrap")
            }
            try await store.insertLiveSegments(meetingID: id, track: track, segments: drafts, onSpeakers: false)
        }
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 6_000_000, autoStopReason: nil)
        #expect(try await store.meetingSegments(id: id).count == 3_000)

        let built = Mutex(Set<String>())
        let page = MeetingPageModel(id: id, context: context(store))
        page.rowAppeared = { id in built.withLock { _ = $0.insert(id) } }
        var library = LibraryFixtures.shipped(.section(.meetings))
        library.path = [.item(.meeting, id)]
        let window = LibraryFixtures.window(library) { ref in
            ref == .item(.meeting, id) ? AnyView(PageColumn(page: page)) : nil
        }
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        // As the live page does on appear: the clock runs from the read to the first rows.
        let started = ContinuousClock.now
        await page.refresh()
        #expect(await eventually { !built.withLock { $0.isEmpty } })
        let elapsed = ContinuousClock.now - started
        #expect(elapsed <= timingBudget(.milliseconds(500)), "first rows after \(elapsed)")
        // Let layout settle, then count: only the rows near the visible range were built.
        try await Task.sleep(for: .milliseconds(200))
        let count = built.withLock { $0.count }
        #expect(count > 0)
        #expect(count < 200, "built \(count) of 3,000 rows")
    }

    /// Opening a meeting reads it: the title is not put into editing with its text selected (task 11.2). Pages open
    /// one after another in both appearances, as the snapshot run opens them.
    @Test func openingAPageLeavesTheTitleAlone() async throws {
        let pages: [MeetingFixtures.Page] = [.final, .final, .recording, .writing, .writing]
        for (index, page) in pages.enumerated() {
            let window = MeetingFixtures.window(page)
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: index.isMultiple(of: 2) ? .aqua : .darkAqua)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(800))
            #expect(!(window.firstResponder is NSText), "\(page) \(index) title is editing")
            window.orderOut(nil)
            window.close()
        }
    }

    /// A live page opens at its newest row; a finished one at its header (task 11.2).
    @Test func livePagesOpenAtTheNewestRow() async throws {
        for (page, atEnd) in [(MeetingFixtures.Page.recording, true), (.final, false)] {
            let window = MeetingFixtures.window(page)
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            // A short window, so every page is taller than its column.
            window.setContentSize(NSSize(width: 900, height: 420))
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(800))
            let scroll = try #require(Self.meetingScrollView(in: window.contentView))
            let document = try #require(scroll.documentView)
            let visible = scroll.contentView.bounds
            let hidden = document.frame.height - visible.maxY
            #expect(document.frame.height > visible.height, "\(page) fits, so it proves nothing")
            #expect((hidden < 2) == atEnd, "\(page) leaves \(hidden) pt below")
            window.orderOut(nil)
            window.close()
        }
    }

    /// The page column over a page model, as the live owner view draws it.
    private struct PageColumn: View {
        let page: MeetingPageModel

        var body: some View {
            if let state = page.state {
                MeetingItemColumn(state: state, actions: page.actions)
            } else {
                Color.clear
            }
        }
    }

    /// The tallest scroll view in the window: the page's, not the sidebar's.
    private static func meetingScrollView(in view: NSView?) -> NSScrollView? {
        scrollViews(in: view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private static func scrollViews(in view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func until(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }
}
