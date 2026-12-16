import HaloUI
import Testing

/// Tab and the arrows on the Day and Week grid (add-calendar-views D20).
@Suite struct CalendarGridStopsTests {
    private typealias Stops = CalendarGridStops<String>

    /// Monday: an all-day bar, 9:00 and two side by side at 10:00. Wednesday: 8:00 and 15:00.
    private let stops = Stops([
        .init(id: "wed-3pm", column: 2, minute: 900), .init(id: "mon-10b", column: 0, minute: 600, x: 60),
        .init(id: "mon-10a", column: 0, minute: 600, x: 0), .init(id: "mon-9", column: 0, minute: 540),
        .init(id: "offsite", column: 0, minute: -1), .init(id: "wed-8", column: 2, minute: 480),
    ])

    @Test func tabVisitsEveryStopInTimeOrderThenLeavesTheGrid() {
        var order: [String] = []
        var current: String?
        while let next = stops.next(after: current) {
            order.append(next)
            current = next
        }
        #expect(order == ["offsite", "mon-9", "mon-10a", "mon-10b", "wed-8", "wed-3pm"])
        #expect(stops.next(after: "wed-8", backward: true) == "mon-10b")
        #expect(stops.next(after: "offsite", backward: true) == nil)
        #expect(stops.next(after: nil, backward: true) == "wed-3pm")
        #expect(Stops([]).next(after: nil) == nil)
    }

    @Test func tabStartsFromTheSlotCursor() {
        #expect(stops.next(after: nil, cursor: (0, 570)) == "mon-10a")
        #expect(stops.next(after: nil, cursor: (0, 600)) == "mon-10a")
        #expect(stops.next(after: nil, cursor: (1, 0)) == "wed-8")
        #expect(stops.next(after: nil, cursor: (1, 0), backward: true) == "mon-10b")
        #expect(stops.next(after: nil, cursor: (2, 1_000)) == nil)
    }

    @Test func arrowsStayInTheDayOrFindTheNearestOnTheNextDayWithEvents() {
        #expect(stops.nearest(.down, to: "mon-9") == "mon-10a")
        #expect(stops.nearest(.up, to: "mon-9") == "offsite")
        #expect(stops.nearest(.up, to: "offsite") == nil)
        #expect(stops.nearest(.down, to: "mon-10b") == nil)
        // Tuesday is empty, so the arrow lands on Wednesday.
        #expect(stops.nearest(.right, to: "mon-9") == "wed-8")
        #expect(stops.nearest(.left, to: "wed-3pm") == "mon-10a")
        #expect(stops.nearest(.right, to: "wed-8") == nil)
        #expect(stops.nearest(.down, to: "gone") == nil)
    }
}
