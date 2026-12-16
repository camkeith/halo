import AppKit
import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// add-calendar-views D36: ⌘1 to ⌘4 in Calendar still select their sections and say once how Calendar changes
/// its view; ⌘T, while no menu binds it, says once where Today is and changes nothing; never during a dictation.
@MainActor @Suite(.serialized) struct CalendarViewChordTipTests {
    @Test func sectionChordLeavingCalendarShowsTheTipOnceWithBack() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.controller.selectSection(.home, viaChord: true)
        #expect(fixture.state.destination == .section(.home))
        #expect(fixture.state.notice == CalendarChordTip.viewChords.notice(leftCalendar: true))
        #expect(fixture.state.notice?.action == .backToCalendar)
        fixture.state.notice = nil
        fixture.controller.selectSection(.calendar, viaChord: false)
        fixture.controller.selectSection(.home, viaChord: true)
        #expect(fixture.state.destination == .section(.home))
        #expect(fixture.state.notice == nil)
    }

    @Test func calendarsOwnChordShowsTheTipWithoutBack() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.controller.selectSection(.calendar, viaChord: true)
        #expect(fixture.state.destination == .section(.calendar))
        #expect(fixture.state.notice == CalendarChordTip.viewChords.notice())
    }

    @Test func aClickOrAnotherSectionShowsNothing() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.controller.selectSection(.dictations, viaChord: false)
        #expect(fixture.state.notice == nil)
        fixture.controller.selectSection(.home, viaChord: true)
        #expect(fixture.state.destination == .section(.home))
        #expect(fixture.state.notice == nil, "the chord was not pressed in Calendar")
    }

    @Test func commandTSaysWhereTodayIsOnceAndChangesNothing() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.section.commandTIsFree = true
        fixture.section.show(.week, containing: FakeCalendar.date(30, 11))
        let period = fixture.section.model.period
        #expect(fixture.section.handleViewKey("t", command: true))
        #expect(fixture.state.notice == CalendarChordTip.today.notice())
        #expect(fixture.section.model.period == period)
        fixture.state.notice = nil
        #expect(fixture.section.handleViewKey("t", command: true))
        #expect(fixture.state.notice == nil)
        #expect(fixture.section.model.period == period)
    }

    @Test func noCommandTOnceTodayNoteIsBound() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.section.commandTIsFree = false
        #expect(!fixture.section.handleViewKey("t", command: true))
        #expect(fixture.state.notice == nil)
    }

    @Test func noTipDuringADictation() {
        let fixture = Fixture(dictationState: .listening(.pushToTalk, sessionID: UUID()))
        defer { fixture.close() }
        fixture.controller.selectSection(.dictations, viaChord: true)
        #expect(fixture.state.destination == .section(.dictations))
        #expect(fixture.state.notice == nil)
        #expect(!CalendarSettingsStore(defaults: fixture.defaults).tipShown(.viewChords))
    }

    @MainActor final class Fixture {
        let defaults = LibraryTestStore.defaults()
        let harness = CalendarModelHarness(events: [])
        let section: CalendarSection
        let controller: MainWindowController
        let library: LibraryWindowModel

        var state: LibraryWindowState {
            get { library.state }
            set { library.state = newValue }
        }

        init(dictationState: DictationState = .idle) {
            library = LibraryWindowModel(store: nil, defaults: defaults)
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: CalendarFixtureRouter(),
                datePicker: SystemCalendarDatePickerProvider(), dictationState: { dictationState })
            section.showNotice = { [weak library] notice in library?.state.notice = notice }
            controller = MainWindowController(model: library, calendar: section)
            controller.window.setFrameAutosaveName("")
            library.state.select(.section(.calendar))
            library.state.notice = nil
        }

        func close() { controller.window.close() }
    }
}
