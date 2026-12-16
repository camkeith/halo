import AppKit
import Foundation
import Testing

@testable import Halo

/// The calendar's clock on the library window's one minute timer (add-calendar-views D29, D6, review S1;
/// improve-timeline D13).
@MainActor @Suite struct CalendarClockTests {
    let minuteClock = TestClock()
    let center = NotificationCenter()
    let workspace = NotificationCenter()
    /// 20 seconds into a minute.
    let start = Date(timeIntervalSinceReferenceDate: 819_999_960 + 20)
    let wall: Wall
    let library: LibraryWindowModel
    let clock: LibraryCalendarClock

    @MainActor final class Wall {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @MainActor final class TickBox { var ticks: [Date] = [] }

    init() {
        let wall = Wall(start)
        self.wall = wall
        library = LibraryWindowModel(
            store: nil, defaults: LibraryTestStore.defaults(), currentDate: { wall.now }, notificationCenter: center,
            workspaceNotificationCenter: workspace, minuteClock: minuteClock)
        clock = LibraryCalendarClock(library: library)
    }

    /// Collects the ticks a stream delivers into an array the test reads.
    private func collect() -> (box: TickBox, task: Task<Void, Never>) {
        let box = TickBox()
        let stream = clock.ticks()
        let task = Task { @MainActor in
            for await tick in stream { box.ticks.append(tick) }
        }
        return (box, task)
    }

    @Test func theWindowsMinuteTimerTicksTheCalendar() async throws {
        let (box, task) = collect()
        defer { task.cancel() }
        library.setWindowVisible(true)
        defer { library.setWindowVisible(false) }
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks == [start] })
        try #require(await eventually { minuteClock.sleepers == 1 })

        wall.now = start.addingTimeInterval(39)
        minuteClock.advance(by: .seconds(39))
        #expect(minuteClock.sleepers == 1)
        wall.now = start.addingTimeInterval(40)
        minuteClock.advance(by: .seconds(1))
        #expect(await eventually { box.ticks.last == wall.now })
        #expect(box.ticks.count == 2)
        #expect(clock.now == wall.now)
        #expect(library.state.clock == wall.now)
        // One timer for the whole window.
        #expect(await eventually { minuteClock.sleepers == 1 })
    }

    @Test func dayClockZoneAndWakeEachTick() async {
        let (box, task) = collect()
        defer { task.cancel() }
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks.count == 1 })
        let posts: [(NotificationCenter, Notification.Name)] = [
            (center, .NSCalendarDayChanged), (center, .NSSystemClockDidChange), (center, .NSSystemTimeZoneDidChange),
            (workspace, NSWorkspace.didWakeNotification),
        ]
        for (index, (target, name)) in posts.enumerated() {
            wall.now = start.addingTimeInterval(Double(index + 1) * 7)
            target.post(name: name, object: nil)
            #expect(await eventually { box.ticks.count == index + 2 })
            #expect(box.ticks.last == wall.now)
        }
    }

    @Test func noTickWhileNoSurfaceIsVisible() async {
        let (box, task) = collect()
        defer { task.cancel() }
        center.post(name: .NSCalendarDayChanged, object: nil)
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks.count == 1 })
        clock.setSurfaceVisible(false)
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        // Visible again, it ticks at once with the current minute, and nothing arrived while it was hidden.
        wall.now = start.addingTimeInterval(600)
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks.last == wall.now })
        #expect(box.ticks == [start, wall.now])
        #expect(minuteClock.sleepers == 0)
    }
}
