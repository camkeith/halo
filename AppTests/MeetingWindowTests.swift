import AppKit
import Foundation
import HaloCore
import HaloData
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The meeting window (add-meeting-capture D16) over a temporary store: one window per meeting, renames with
/// Edit › Undo, Delete Meeting..., and a 3,000-segment meeting that builds only the rows near the visible range.
@MainActor @Suite(.serialized) struct MeetingWindowTests {
    private final class Changes {
        var count = 0
    }

    private func context(_ store: LocalStore, changes: Changes = Changes()) -> MeetingPageContext {
        MeetingPageContext(
            store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
            downloadEchoModel: {}, openMeetingAudio: {}, onChanged: { changes.count += 1 })
    }

    private func meeting(_ store: LocalStore, title: String? = "Weekly sync") async throws -> String {
        let id = try await store.createMeeting(
            createdAt: Date(), title: title, sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 60_000, autoStopReason: nil)
        return id
    }

    @Test func oneWindowPerMeeting() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let first = try await meeting(temporary.store)
        let second = try await meeting(temporary.store, title: "Retro")
        let windows = MeetingWindows(context: context(temporary.store))
        let a = windows.show(first)
        let again = windows.show(first)
        #expect(a === again)
        #expect(windows.controllers.count == 1)
        #expect(a.window.isVisible)
        #expect(a.window.frame.size.width >= MeetingWindowController.minimumSize.width)
        #expect(a.window.contentMinSize == MeetingWindowController.minimumSize)
        #expect(a.window.toolbarStyle == .unified)
        windows.show(second)
        #expect(windows.controllers.count == 2)
        #expect(await eventually { a.model.state?.title == "Weekly sync" })
        for controller in windows.controllers.values { controller.window.close() }
        #expect(windows.controllers.isEmpty)
    }

    @Test func renameAndUndoThroughEditUndo() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let changes = Changes()
        let windows = MeetingWindows(context: context(store, changes: changes))
        let controller = windows.show(id)
        defer { controller.window.close() }
        await controller.model.rename("Planning")
        #expect(try await store.meeting(id: id)?.title == "Planning")
        #expect(changes.count == 1)
        let undo = try #require(controller.window.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        #expect(await until { (try? await store.meeting(id: id))?.title == "Weekly sync" })
        #expect(await eventually { controller.model.state?.title == "Weekly sync" })
        #expect(undo.canRedo)
        undo.redo()
        #expect(await until { (try? await store.meeting(id: id))?.title == "Planning" })

        // Rename Call Audio and its undo.
        await controller.model.renameCallAudio("Dana")
        #expect(try await store.meeting(id: id)?.speakerOthers == "Dana")
        undo.undo()
        #expect(await until { (try? await store.meeting(id: id))?.speakerOthers == nil })
    }

    @Test func deleteClosesTheWindowAndTrashesTheMeeting() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let changes = Changes()
        let windows = MeetingWindows(context: context(store, changes: changes))
        let controller = windows.show(id)
        #expect(await eventually { controller.model.state != nil })
        await controller.model.delete()
        #expect(!controller.window.isVisible)
        #expect(windows.controllers.isEmpty)
        #expect(try await store.meeting(id: id)?.trashedAt != nil)
        #expect(try await store.libraryRows(.meeting).isEmpty)
        #expect(changes.count == 1)
    }

    /// Spec scenario "Long meeting".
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
        try await store.setMeetingState(
            id: id, .done, endedAt: Date(), durationMs: 6_000_000, autoStopReason: nil)
        #expect(try await store.meetingSegments(id: id).count == 3_000)

        let built = Mutex(Set<String>())
        let model = MeetingPageModel(id: id, context: context(store))
        model.rowAppeared = { id in built.withLock { _ = $0.insert(id) } }
        let controller = MeetingWindowController(model: model)
        defer { controller.window.close() }
        let started = ContinuousClock.now
        controller.show()
        #expect(await eventually { !built.withLock { $0.isEmpty } })
        let elapsed = ContinuousClock.now - started
        #expect(elapsed <= timingBudget(.milliseconds(500)), "first rows after \(elapsed)")
        // Let layout settle, then count: only the rows near the visible range were built.
        try await Task.sleep(for: .milliseconds(200))
        let count = built.withLock { $0.count }
        #expect(count > 0)
        #expect(count < 200, "built \(count) of 3,000 rows")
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
