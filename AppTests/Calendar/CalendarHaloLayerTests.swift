import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct CalendarHaloLayerTests {
    @Test func theDayColumnDrawsOnlyTicksForKeptDictationsAndUpdatesAfterDeletion() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let now = FakeCalendar.date(9, 11)
        let days = [Calendar.current.startOfDay(for: now)]
        for minute in [2, 6, 10, 14] {
            _ = try await temporary.store.insertDictation(
                rawText: "Cluster fixture", cleanedText: nil, bundleID: nil,
                createdAt: FakeCalendar.date(9, 14, minute))
        }
        let singleton = try await temporary.store.insertDictation(
            rawText: "Single fixture", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 15))
        let history = DictationHistory(settings: temporaryHistorySettings(), stopPlayback: {})
        let source = DictationCalendarSource(store: temporary.store, history: history)
        let harness = CalendarModelHarness(haloSources: [source])
        let model = harness.model
        try #require(await eventually { model.haloItems.count == 5 })

        func column(showDictations: Bool) throws -> NSBitmapImageRep {
            var settings = CalendarSettings()
            settings.hourHeight = 60
            if !showDictations { settings.haloKinds.remove(.dictation) }
            let grid = CalendarWeekGrid(
                days: days, occurrences: [], calendar: .current, settings: settings,
                dayWidth: 112, allDayOpen: false)
            let context = CalendarGridContext(
                grid: grid, model: model, selection: nil, isFocused: false, now: now,
                increaseContrast: false, select: { _ in }, openDay: { _ in },
                popovers: CalendarPopoverCoordinator(), beforeOpenEvent: {})
            let view = CalendarDayColumnView(context: context, dayIndex: 0, titleSize: 12, width: 120, height: 1440)
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }

        let hidden = try column(showDictations: false)
        let visible = try column(showDictations: true)
        func changedColumns(at y: Int, in bitmap: NSBitmapImageRep) -> [Int] {
            (0..<120).filter { x in bitmap.colorAt(x: x, y: y) != hidden.colorAt(x: x, y: y) }
        }
        #expect(changedColumns(at: 842, in: visible) == [115, 116, 117, 118])
        #expect(changedColumns(at: 900, in: visible) == [116, 117])
        #expect(changedColumns(at: 854, in: visible).isEmpty)
        let dictations = await DictationsModelTests().makeModel(
            temporary.store, speech: ScriptedSpeech([]).transcriber, history: history)
        await dictations.delete(id: singleton)
        try #require(await eventually { model.haloItems.count == 4 })
        let afterDelete = try column(showDictations: true)
        #expect(changedColumns(at: 900, in: afterDelete).isEmpty)
        #expect(changedColumns(at: 842, in: afterDelete) == [115, 116, 117, 118])
    }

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
