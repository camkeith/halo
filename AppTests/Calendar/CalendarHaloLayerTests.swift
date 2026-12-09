import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct CalendarHaloLayerTests {
    @Test func dayAgendaShowsKeptDictationWithoutCalendarAccessAndFollowsDeletion() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let now = FakeCalendar.date(9, 11)
        let title = "Synthetic words for the Day agenda"
        let id = try await temporary.store.insertDictation(
            rawText: title, cleanedText: nil, bundleID: nil, createdAt: now)
        let defaults = try #require(UserDefaults(suiteName: "CalendarHaloLayerTests.\(UUID())"))
        let history = DictationHistory(settings: temporaryHistorySettings(), stopPlayback: {})
        let backend = FakeCalendarBackend(database: FakeCalendarDatabase(authorization: .denied))
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let library = LibraryWindowModel(store: temporary.store, defaults: defaults)
        let section = AppDelegate.makeCalendarSection(
            library: library, service: service, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: now), baseCalendar: .current, localStore: temporary.store, history: history)
        let ownerView = LibraryOwnerViews.make(library: library, dictations: nil, calendar: section)
        let host = NSHostingView(rootView: try #require(ownerView(.section(.calendar))))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        section.openDay(now)
        host.layoutSubtreeIfNeeded()

        try #require(await eventually { service.access == .denied })
        #expect(section.sourcedKinds == [.dictation])
        func agendaItems() -> [CalendarHaloItem] {
            CalendarDayLedgerView(model: section.model, settings: section.settings, calendar: section.calendar)
                .haloItems
        }
        try #require(await eventually { agendaItems().map(\.id) == [id] })
        #expect(agendaItems().map(\.title) == [title])

        let dictations = await DictationsModelTests().makeModel(
            temporary.store, speech: ScriptedSpeech([]).transcriber, history: history)
        await dictations.delete(id: id)
        #expect(await eventually { agendaItems().isEmpty })
        #expect(section.model.period.view == .day)
        #expect(backend.fetchCount == 0)
    }
}
