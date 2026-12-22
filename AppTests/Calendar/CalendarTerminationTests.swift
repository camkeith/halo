import Foundation
import HaloCore
import Testing

@testable import Halo

/// Quitting inside a delete's Undo wait (add-calendar-editing D9).
@MainActor @Suite struct CalendarTerminationTests {
    private var event: FakeCalendarDatabase.Event {
        FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))
    }

    @Test func withNothingWaitingItQuitsAtOnce() {
        let fixture = CalendarWriterFixture()
        let termination = CalendarTermination(writer: fixture.writer)
        #expect(termination.request { _ in } == .terminateNow)
    }

    @Test func aWaitingDeleteIsWrittenBeforeTheReply() async throws {
        let fixture = CalendarWriterFixture([event])
        await fixture.writer.delete(try await fixture.first())
        let termination = CalendarTermination(writer: fixture.writer)
        var replies: [Bool] = []
        var titlesAtReply: [String] = ["unread"]
        #expect(
            termination.request {
                replies.append($0)
                titlesAtReply = fixture.titles
            } == .terminateLater)
        try #require(await eventually { !replies.isEmpty })
        #expect(replies == [true])
        #expect(titlesAtReply.isEmpty)
        fixture.gate.fire()
    }

    @Test func aSaveUnderWayIsWrittenBeforeTheReply() async throws {
        let fixture = CalendarWriterFixture()
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        let saving = Task { await fixture.writer.create(fixture.draft()) }
        try #require(await eventually { fixture.writer.hasUnfinishedWork })
        let termination = CalendarTermination(writer: fixture.writer)
        var titlesAtReply: [String]?
        #expect(termination.request { _ in titlesAtReply = fixture.titles } == .terminateLater)
        #expect(titlesAtReply == nil)
        release.signal()
        try #require(await eventually { titlesAtReply != nil })
        #expect(titlesAtReply == ["Lunch"])
        _ = await saving.value
        #expect(!fixture.writer.hasUnfinishedWork)
    }

    @Test func arrowPressesNotYetSavedAreSavedBeforeTheReply() async throws {
        let fixture = CalendarWriterFixture()
        var pressed = true
        let termination = CalendarTermination(
            writer: fixture.writer, hasPresses: { pressed }, savePresses: { pressed = false })
        var pressedAtReply: Bool?
        #expect(termination.request { _ in pressedAtReply = pressed } == .terminateLater)
        try #require(await eventually { pressedAtReply != nil })
        #expect(pressedAtReply == false)
    }

    @Test func aStuckWriteRepliesAfterTheLimit() async throws {
        let fixture = CalendarWriterFixture([event])
        await fixture.writer.delete(try await fixture.first())
        // The store's queue is held, so the write cannot finish.
        let release = DispatchSemaphore(value: 0)
        fixture.service.store.queue.async { release.wait() }
        defer { release.signal() }
        let limit = CalendarWaitGate()
        let termination = CalendarTermination(writer: fixture.writer, sleep: { await limit.sleep($0) })
        var replies: [Bool] = []
        _ = termination.request { replies.append($0) }
        try #require(await eventually { limit.waitingCount == 1 })
        #expect(replies.isEmpty)
        #expect(limit.delays == [.seconds(2)])
        limit.fire()
        try #require(await eventually { replies == [true] })
        #expect(fixture.titles == ["Event"])
        fixture.gate.fire()
    }
}
