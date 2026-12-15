import Foundation

/// The calendar's one time source (add-calendar-views D29, D6): `now`, and ticks at each minute boundary, on day
/// change, on clock and time zone changes and on wake. Every calendar surface reads the same `now` from a tick, so the
/// now line, its pill, the minutes left and the now and next line change together.
protocol CalendarClock: AnyObject {
    var now: Date { get }
    /// Each tick's `now`, from the call on, until the stream is dropped.
    func ticks() -> AsyncStream<Date>
}

/// `CalendarClock` on the library window's own clock (improve-timeline D13; review S1, R14), so the app runs one minute
/// timer. It passes ticks on only while a calendar surface is visible; becoming visible ticks at once, so a surface
/// never shows a stale minute.
final class LibraryCalendarClock: CalendarClock {
    private let library: LibraryWindowModel
    private var subscribers: [UUID: AsyncStream<Date>.Continuation] = [:]
    private(set) var isSurfaceVisible = false

    init(library: LibraryWindowModel) {
        self.library = library
        library.clockTicked = { [weak self] in self?.yield($0) }
    }

    isolated deinit {
        for subscriber in subscribers.values { subscriber.finish() }
    }

    var now: Date { library.clockNow }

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
        yield(now)
    }

    private func yield(_ now: Date) {
        guard isSurfaceVisible else { return }
        for subscriber in subscribers.values { subscriber.yield(now) }
    }
}
