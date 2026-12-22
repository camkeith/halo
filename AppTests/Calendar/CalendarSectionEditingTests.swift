import Foundation
import HaloCore
import Testing

@testable import Halo

/// The ways into the editor and what it does with the grid (add-calendar-editing 1.11, 1.12, 5.4).
@MainActor @Suite(.serialized) struct CalendarSectionEditingTests {
    private struct Fixture {
        let harness: CalendarSectionHarness
        var section: CalendarSection { harness.section }
        var backend: FakeCalendarBackend { harness.model.backend }
    }

    private func makeFixture(available: Bool = true) async throws -> Fixture {
        let harness = CalendarSectionHarness(
            events: [CalendarModelHarness.event("a", title: "Standup", day: 9, hour: 10)],
            configure: { $0.editing = true })
        harness.section.isEditingAvailable = { available }
        harness.section.nudgeDelay = .seconds(3600)
        harness.section.setVisible(true)
        harness.section.setWindowVisible(true)
        try #require(await harness.model.drawn(["a"]))
        return Fixture(harness: harness)
    }

    private func draftBlock(_ section: CalendarSection) -> CalendarOccurrence? {
        section.model.occurrences[CalendarPendingOverlay.draftKey]
    }

    @Test func nothingOpensInABuildThatCannotChangeCalendars() async throws {
        let fixture = try await makeFixture(available: false)
        fixture.section.newEvent()
        #expect(!fixture.section.canAddEvents)
        #expect(fixture.section.editor == nil)
        #expect(!fixture.section.showsSheet)
    }

    @Test func aNewEventFollowsTheSlotIsDrawnAndIsSavedOnce() async throws {
        let fixture = try await makeFixture()
        fixture.section.newEvent(at: FakeCalendar.date(10, 14))
        try #require(await eventually { fixture.section.editor != nil })
        let editor = try #require(fixture.section.editor)
        #expect(editor.draft.start == FakeCalendar.date(10, 14))
        #expect(editor.draft.end == FakeCalendar.date(10, 15))
        editor.draft.title = "Lunch"
        try #require(await eventually { draftBlock(fixture.section)?.title == "Lunch" })

        fixture.section.saveEditor()
        try #require(await eventually { fixture.section.editor == nil })
        #expect(fixture.backend.writes == ["create"])
        #expect(draftBlock(fixture.section) == nil)
    }

    @Test func cancelWritesNothingAndTakesTheBlockAway() async throws {
        let fixture = try await makeFixture()
        fixture.section.newEvent()
        try #require(await eventually { fixture.section.editor != nil })
        try #require(await eventually { draftBlock(fixture.section) != nil })
        fixture.section.closeEditor()
        #expect(fixture.backend.writes.isEmpty)
        try #require(await eventually { draftBlock(fixture.section) == nil })
    }

    @Test func nudgesThatCancelOutWriteNothing() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        let start = try #require(fixture.section.model.occurrences[key]?.start)
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false)
        try #require(
            await eventually { fixture.section.model.occurrences[key]?.start == start.addingTimeInterval(900) })
        fixture.section.nudgeSelection(minutes: -15, fromKeyboard: false)
        await fixture.section.saveNudge()
        #expect(fixture.backend.writes.isEmpty)
        try #require(await eventually { fixture.section.model.occurrences[key]?.start == start })
    }

    @Test func fourPressesMakeOneWrite() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.model.selection = .event(key)
        for _ in 0..<4 { fixture.section.nudgeSelection(minutes: 15, fromKeyboard: false) }
        await fixture.section.saveNudge()
        #expect(fixture.backend.writes.count == 1)
    }

    @Test func theKeyboardNudgeDoesNothingWhileVoiceOverRuns() async throws {
        let fixture = try await makeFixture()
        fixture.section.isVoiceOverRunning = { true }
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.model.selection = .event(key)
        fixture.section.nudgeSelection(minutes: 15)
        await fixture.section.saveNudge()
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func aChangeMadeElsewhereKeepsTheEditorAndKeepMineSaves() async throws {
        let fixture = try await makeFixture()
        let key = try #require(fixture.section.model.occurrences.keys.first)
        fixture.section.editEvent(key)
        try #require(await eventually { fixture.section.editor?.isLoadingDetail == false })
        let editor = try #require(fixture.section.editor)
        editor.draft.title = "Mine"
        fixture.harness.model.database.update(itemID: "a") { $0.fields.title = "Theirs" }

        fixture.section.saveEditor()
        try #require(await eventually { editor.conflict != nil })
        #expect(fixture.backend.writes.isEmpty)
        #expect(fixture.section.editor === editor)

        fixture.section.resolveConflict(keepingMine: true)
        try #require(await eventually { fixture.section.editor == nil })
        #expect(fixture.backend.writes.count == 1)
    }
}
