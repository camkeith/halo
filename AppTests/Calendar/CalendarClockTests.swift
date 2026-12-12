import AppKit
import Foundation
import HaloPlatform
import Testing

@testable import Halo

/// A scheduler whose one-shot timers the test fires by hand.
@MainActor final class ManualTimerScheduler: CalendarTimerScheduling {
    final class Token: CalendarTimerToken {
        let delay: TimeInterval
        let fire: @MainActor () -> Void
        var cancelled = false
        init(delay: TimeInterval, fire: @escaping @MainActor () -> Void) {
            self.delay = delay
            self.fire = fire
        }
        func cancel() { cancelled = true }
    }

    private(set) var tokens: [Token] = []

    var pending: [Token] { tokens.filter { !$0.cancelled } }

    func schedule(after delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> any CalendarTimerToken {
        let token = Token(delay: delay, fire: fire)
        tokens.append(token)
        return token
    }

    /// Fires the one pending timer.
    func fire() {
        guard let token = pending.last else { return }
        token.cancelled = true
        token.fire()
    }
}

/// The interim minute clock (add-calendar-views D29, D6, review S1) and the local `isLive` mapping.
@MainActor @Suite struct CalendarClockTests {
    let scheduler = ManualTimerScheduler()
    let center = NotificationCenter()
    let workspace = NotificationCenter()
    /// 20 seconds into a minute.
    let start = Date(timeIntervalSinceReferenceDate: 819_999_960 + 20)
    @MainActor final class Now {
        var date: Date
        init(_ date: Date) { self.date = date }
    }

    private func makeClock(_ now: Now) -> LocalMinuteClock {
        LocalMinuteClock(date: { now.date }, scheduler: scheduler, center: center, workspaceCenter: workspace)
    }

    /// Collects the ticks a stream delivers into an array the test reads.
    private func collect(_ clock: LocalMinuteClock) -> (box: TickBox, task: Task<Void, Never>) {
        let box = TickBox()
        let stream = clock.ticks()
        let task = Task { @MainActor in
            for await tick in stream { box.ticks.append(tick) }
        }
        return (box, task)
    }

    @MainActor final class TickBox { var ticks: [Date] = [] }

    @Test func secondsToTheNextMinuteBoundary() {
        #expect(LocalMinuteClock.secondsToNextMinute(after: start) == 40)
        #expect(LocalMinuteClock.secondsToNextMinute(after: Date(timeIntervalSinceReferenceDate: 819_999_960)) == 60)
        #expect(LocalMinuteClock.secondsToNextMinute(after: Date(timeIntervalSinceReferenceDate: -30)) == 30)
    }

    @Test func ticksAtEachMinuteBoundaryWhileVisible() async {
        let now = Now(start)
        let clock = makeClock(now)
        let (box, task) = collect(clock)
        defer { task.cancel() }
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks == [start] })
        // The timer waits for the next boundary, then for a whole minute after it.
        #expect(scheduler.pending.map(\.delay) == [40])
        now.date = start.addingTimeInterval(40)
        scheduler.fire()
        #expect(await eventually { box.ticks.count == 2 })
        #expect(box.ticks.last == now.date)
        #expect(scheduler.pending.map(\.delay) == [60])
        #expect(clock.now == now.date)
    }

    @Test func dayClockZoneAndWakeEachTick() async {
        let now = Now(start)
        let clock = makeClock(now)
        let (box, task) = collect(clock)
        defer { task.cancel() }
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks.count == 1 })
        let posts: [(NotificationCenter, Notification.Name)] = [
            (center, .NSCalendarDayChanged), (center, .NSSystemClockDidChange), (center, .NSSystemTimeZoneDidChange),
            (workspace, NSWorkspace.didWakeNotification),
        ]
        for (index, (target, name)) in posts.enumerated() {
            // A clock change moves the boundary, so each tick schedules again from the new now.
            now.date = start.addingTimeInterval(Double(index + 1) * 7)
            target.post(name: name, object: nil)
            #expect(await eventually { box.ticks.count == index + 2 })
            #expect(box.ticks.last == now.date)
            #expect(scheduler.pending.count == 1)
            #expect(scheduler.pending.first?.delay == LocalMinuteClock.secondsToNextMinute(after: now.date))
        }
    }

    @Test func noTimerWhileNoSurfaceIsVisible() async {
        let now = Now(start)
        let clock = makeClock(now)
        let (box, task) = collect(clock)
        defer { task.cancel() }
        #expect(!clock.hasScheduledTimer)
        center.post(name: .NSCalendarDayChanged, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!clock.hasScheduledTimer)
        #expect(scheduler.tokens.isEmpty)
        clock.setSurfaceVisible(true)
        #expect(clock.hasScheduledTimer)
        clock.setSurfaceVisible(false)
        #expect(!clock.hasScheduledTimer)
        #expect(scheduler.pending.isEmpty)
        // Hidden, a notification neither ticks nor schedules.
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        await Task.yield()
        #expect(scheduler.pending.isEmpty)
        #expect(await eventually { box.ticks.count == 1 })
        // Visible again, it ticks at once with the current minute.
        now.date = start.addingTimeInterval(600)
        clock.setSurfaceVisible(true)
        #expect(await eventually { box.ticks.count == 2 })
        #expect(box.ticks.last == now.date)
    }

    @Test func liveOnlyWhileListening() {
        let session = UUID()
        #expect(CalendarLive.isLive(.listening(.pushToTalk, sessionID: session)))
        #expect(!CalendarLive.isLive(.idle))
        #expect(!CalendarLive.isLive(.paused(.pushToTalk, sessionID: session)))
        #expect(!CalendarLive.isLive(.finalizing(sessionID: session)))
        #expect(!CalendarLive.isLive(.inserted(.verified, appName: nil)))
        #expect(!CalendarLive.isLive(.failed(.nothingHeard)))
    }
}
