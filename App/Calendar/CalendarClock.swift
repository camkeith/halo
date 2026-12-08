import AppKit
import HaloPlatform

/// The calendar's one time source (add-calendar-views D29, D6): `now`, and ticks at each minute boundary, on day
/// change, on clock and time zone changes and on wake. Every calendar surface reads the same `now` from a tick, so the
/// now line, its pill, the minutes left and the now and next line change together. add-calendar-links points it at
/// improve-timeline's shared clock and removes `LocalMinuteClock` (review S1).
protocol CalendarClock: AnyObject {
    var now: Date { get }
    /// Each tick's `now`, from the call on, until the stream is dropped.
    func ticks() -> AsyncStream<Date>
}

/// Schedules the one pending minute timer; tests fire it by hand.
protocol CalendarTimerScheduling: AnyObject {
    /// Calls `fire` once after `delay` seconds; the token cancels it.
    func schedule(after delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> any CalendarTimerToken
}

protocol CalendarTimerToken: AnyObject {
    func cancel()
}

/// A one-shot `Timer` on the main run loop in the common modes, with the 1 s tolerance D29 allows.
final class MainRunLoopTimerScheduler: CalendarTimerScheduling {
    private final class Token: CalendarTimerToken {
        let timer: Timer
        init(_ timer: Timer) { self.timer = timer }
        func cancel() { timer.invalidate() }
    }

    func schedule(after delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> any CalendarTimerToken {
        let timer = Timer(timeInterval: max(0, delay), repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        return Token(timer)
    }
}

/// The interim `CalendarClock` until improve-timeline's shared clock is adopted (D29). Its minute timer exists only
/// while a calendar surface is visible; the system notifications tick only then too, and becoming visible ticks at once
/// so a surface never shows a stale minute.
final class LocalMinuteClock: CalendarClock {
    private let date: @MainActor () -> Date
    private let scheduler: any CalendarTimerScheduling
    private var timer: (any CalendarTimerToken)?
    private var subscribers: [UUID: AsyncStream<Date>.Continuation] = [:]
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private(set) var isSurfaceVisible = false

    /// True while the minute timer is scheduled.
    var hasScheduledTimer: Bool { timer != nil }

    init(
        date: @escaping @MainActor () -> Date = { Date() },
        scheduler: any CalendarTimerScheduling = MainRunLoopTimerScheduler(),
        center: NotificationCenter = .default,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.date = date
        self.scheduler = scheduler
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observe(center, name)
        }
        observe(workspaceCenter, NSWorkspace.didWakeNotification)
    }

    isolated deinit {
        timer?.cancel()
        for observer in observers { observer.center.removeObserver(observer.token) }
        for subscriber in subscribers.values { subscriber.finish() }
    }

    var now: Date { date() }

    func ticks() -> AsyncStream<Date> {
        let (stream, continuation) = AsyncStream.makeStream(of: Date.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
        return stream
    }

    /// The calendar section (or the Day ledger) shows in a visible window, or no longer does.
    func setSurfaceVisible(_ visible: Bool) {
        guard visible != isSurfaceVisible else { return }
        isSurfaceVisible = visible
        if visible {
            tick()
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    /// Seconds from `date` to the next minute boundary, in (0, 60]. Every time zone in use today is offset by whole
    /// minutes, so a boundary in reference-date seconds is a boundary on the Mac's clock.
    nonisolated static func secondsToNextMinute(after date: Date) -> TimeInterval {
        let into = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
        let normalized = into < 0 ? into + 60 : into
        return 60 - normalized
    }

    /// Yields `now` to every subscriber and schedules the next minute boundary; nothing while hidden.
    private func tick() {
        guard isSurfaceVisible else { return }
        let now = date()
        for subscriber in subscribers.values { subscriber.yield(now) }
        timer?.cancel()
        timer = scheduler.schedule(after: Self.secondsToNextMinute(after: now)) { [weak self] in
            self?.timer = nil
            self?.tick()
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        observers.append((center, token))
    }
}

/// Whether Halo is live for the calendar's now line (D6): improve-timeline's mapping, local until that change merges
/// (then this is removed and its `LibraryWindowModel.isLive(_:)` is used). Only listening is live on develop;
/// add-meeting-capture ORs in recording.
enum CalendarLive {
    static func isLive(_ state: DictationState) -> Bool {
        if case .listening = state { return true }
        return false
    }
}
