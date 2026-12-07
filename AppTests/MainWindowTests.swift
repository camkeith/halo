import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// The develop main window's meeting rows (add-meeting-capture D16, spec "Develop main window meeting rows"): a
/// meeting row opens that meeting's window, and a rename reaches the list.
@MainActor @Suite(.serialized) struct MainWindowTests {
    private func context(_ store: LocalStore, onChanged: @escaping @MainActor () -> Void = {}) -> MeetingPageContext {
        MeetingPageContext(
            store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
            downloadEchoModel: {}, openMeetingAudio: {}, onChanged: onChanged)
    }

    private func meeting(_ store: LocalStore, title: String) async throws -> String {
        let id = try await store.createMeeting(
            createdAt: Date(), title: title, sourceApp: nil, inPerson: false, language: "en", calendarSeriesKey: nil,
            occurrenceDate: nil)
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 1_000, autoStopReason: nil)
        return id
    }

    /// The row's Button calls `openMeeting(row.meetingID)`, which the window host routes to
    /// `MainWindowNavigation.openMeeting`. SwiftUI builds no accessibility tree for rows without an assistive client,
    /// so the test drives that same path from the row the list shows rather than pressing it.
    @Test func aMeetingRowOpensThatMeetingsWindow() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, title: "Quarterly review")
        let windows = MeetingWindows(context: context(store))
        defer {
            for meeting in windows.controllers.values { meeting.window.close() }
        }
        let navigation = MainWindowNavigation(section: .meetings)
        navigation.openMeeting = { windows.show($0) }
        let snapshot = try await AppDelegate.librarySnapshot(store)
        let controller = MainWindowController(navigation: navigation)
        controller.apply(snapshot)
        controller.show()
        defer { controller.window.close() }
        let row = try #require(LibraryViewState(section: .meetings, snapshot: snapshot).rows.first)
        #expect(row.title == "Quarterly review")
        #expect(row.dictationID == nil)
        navigation.openMeeting(try #require(row.meetingID))
        let opened = try #require(windows.controllers[id])
        #expect(opened.window.isVisible)
        #expect(await eventually { opened.model.state?.title == "Quarterly review" })
        // The same row again brings the same window forward.
        navigation.openMeeting(id)
        #expect(windows.controllers.count == 1)
    }

    @Test func aRenameRefreshesTheRowTitle() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, title: "Weekly sync")
        let controller = MainWindowController(navigation: MainWindowNavigation(section: .meetings))
        var shown: LibrarySnapshot?
        let model = MeetingPageModel(
            id: id,
            context: context(store) {
                Task {
                    guard let snapshot = try? await AppDelegate.librarySnapshot(store) else { return }
                    shown = snapshot
                    controller.apply(snapshot)
                }
            })
        await model.refresh()
        await model.rename("Planning")
        #expect(await eventually { shown?.meetings.map(\.title) == ["Planning"] })
        let rows = LibraryViewState(section: .meetings, snapshot: try #require(shown)).rows
        #expect(rows.map(\.title) == ["Planning"])
        #expect(rows.first?.meetingID == id)
    }
}
