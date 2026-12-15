import AppKit
import Foundation
import HaloCore
import HaloPlatform
import HaloUI

@testable import Halo

/// A clock tests set by hand.
@MainActor final class FakeCalendarClock: CalendarClock {
    var now: Date
    private var continuations: [AsyncStream<Date>.Continuation] = []

    init(now: Date) {
        self.now = now
    }

    func ticks() -> AsyncStream<Date> {
        let (stream, continuation) = AsyncStream.makeStream(of: Date.self)
        continuations.append(continuation)
        return stream
    }

    func tick(to date: Date) {
        now = date
        for continuation in continuations { continuation.yield(date) }
    }
}

/// The model harness plus a `CalendarSection` over it: Halo's calendar settings in a suite-named defaults domain,
/// a fake clock on Wednesday, December 9, 2026 at 11:00, the fixture router and the system date picker with a fake
/// presenter. Never the real calendar, the real defaults or a permission request.
@MainActor final class CalendarSectionHarness {
    let model: CalendarModelHarness
    let section: CalendarSection
    let clock: FakeCalendarClock
    let defaults: UserDefaults
    let router = CalendarFixtureRouter()

    init(
        events: [FakeCalendarDatabase.Event] = [], haloSources: [any CalendarHaloItemSource] = [],
        configure: (inout CalendarSettings) -> Void = { _ in },
        dictationState: @escaping @MainActor () -> DictationState = { .idle }
    ) {
        let suite = "CalendarSectionHarness.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        var settings = CalendarSettings()
        configure(&settings)
        let store = CalendarSettingsStore(defaults: defaults)
        store.save(settings)
        model = CalendarModelHarness(events: events, haloSources: haloSources)
        clock = FakeCalendarClock(now: FakeCalendar.date(9, 11))
        section = CalendarSection(
            model: model.model, settingsStore: store, clock: clock, router: router,
            datePicker: SystemCalendarDatePickerProvider(presenter: FakeGoToDatePresenter()), calendar: .current,
            dictationState: dictationState)
    }
}
