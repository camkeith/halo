import Foundation
import HaloCore
import HaloData

/// A kind of Halo's own items on the calendar grid (add-calendar-views D7). A kind with no source is not drawn, not
/// listed in the sidebar's Halo group and not offered in Settings › Calendar.
nonisolated enum CalendarHaloKind: String, Sendable, CaseIterable, Hashable {
    case meeting, recording, dictation
}

/// One Halo item on the grid, as its source reports it (D29). Text stays in memory and is never logged.
nonisolated struct CalendarHaloItem: Sendable, Equatable, Identifiable {
    /// The transcript state a popover names (D15).
    enum State: Sendable, Equatable {
        /// "Final transcript ready".
        case ready
        /// "Writing the final transcript…".
        case writing
        /// "Interrupted".
        case interrupted
        /// A dictation kept without words (its transcription did not finish).
        case untranscribed
    }

    var id: String
    var kind: CalendarHaloKind
    var start: Date
    var end: Date
    /// The meeting or recording title, or a dictation's first words.
    var title: String
    var state: State
    var hasCopyText: Bool

    var canCopyDictation: Bool { kind == .dictation && state == .ready && hasCopyText }
    /// The event this item is linked to, when its source knows one (a meeting started from an event).
    var linkedEvent: OccurrenceKey?
    /// The app the call ran in ("Zoom"), when known.
    var sourceApp: String?
    /// The summary's first line, nil for a transcript-only item.
    var summaryFirstLine: String?
    /// Open next steps, when known.
    var openNextSteps: Int?
    /// Recording now (the gold dot in its well, D7).
    var isLive: Bool
    /// The stored audio length, when the item is a dictation whose length is known.
    var audioMilliseconds: Int?

    init(
        id: String, kind: CalendarHaloKind, start: Date, end: Date, title: String, state: State = .ready,
        linkedEvent: OccurrenceKey? = nil, sourceApp: String? = nil, summaryFirstLine: String? = nil,
        openNextSteps: Int? = nil, isLive: Bool = false, audioMilliseconds: Int? = nil, hasCopyText: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.title = title
        self.state = state
        self.hasCopyText = hasCopyText
        self.linkedEvent = linkedEvent
        self.sourceApp = sourceApp
        self.summaryFirstLine = summaryFirstLine
        self.openNextSteps = openNextSteps
        self.isLive = isLive
        self.audioMilliseconds = audioMilliseconds
    }
}

/// Where one kind of Halo item comes from (D29). `items(in:)` runs off the main actor; `changes()` yields whenever
/// the kind's items may have changed, so the calendar reads the shown range again.
nonisolated protocol CalendarHaloItemSource: AnyObject, Sendable {
    var kind: CalendarHaloKind { get }
    func items(in interval: DateInterval) async throws -> [CalendarHaloItem]
    func changes() -> AsyncStream<Void>
}

/// The store read the dictation source makes. `LocalStore` conforms; tests may pass a temporary one.
nonisolated protocol DictationCalendarStore: Sendable {
    func dictationSummaries(in interval: DateInterval) async throws -> [DictationSummary]
}

extension LocalStore: DictationCalendarStore {}

/// Dictation history's rows for the calendar's dictation lane (D7): every kept dictation that began in the range,
/// oldest first, read through the library off the main actor. It follows the history's change stream, so a new,
/// retried or deleted dictation reaches the lane without a refresh.
nonisolated final class DictationCalendarSource: CalendarHaloItemSource {
    /// Dictations closer than this to a cluster's first one draw as one tick (D7: "a cluster within 15 minutes").
    static let clusterWindow: TimeInterval = 15 * 60

    let kind = CalendarHaloKind.dictation
    private let store: any DictationCalendarStore
    private let history: DictationHistory?

    init(store: any DictationCalendarStore, history: DictationHistory?) {
        self.store = store
        self.history = history
    }

    @concurrent func items(in interval: DateInterval) async throws -> [CalendarHaloItem] {
        try await store.dictationSummaries(in: interval).map(Self.item)
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        guard let history else {
            continuation.finish()
            return stream
        }
        let task = Task {
            for await change in await history.changes() {
                switch change {
                case .changed, .removed, .deletedAll, .reloaded: continuation.yield()
                case .transcribing, .recoveredNotice, .notSaved: break
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    static func item(_ summary: DictationSummary) -> CalendarHaloItem {
        let milliseconds = summary.audioMilliseconds.map { max(0, $0) }
        let length = TimeInterval(milliseconds ?? 0) / 1000
        return CalendarHaloItem(
            id: summary.id, kind: .dictation, start: summary.createdAt,
            end: summary.createdAt.addingTimeInterval(length), title: summary.preview,
            state: summary.state == .untranscribed ? .untranscribed : .ready, audioMilliseconds: milliseconds,
            hasCopyText: summary.hasCopyText)
    }

    /// The lane's ticks (D7): items in start order, grouped while each starts less than 15 minutes after its group's
    /// first item and on the same day in `calendar`, so a tick never spans two day columns.
    static func clusters(_ items: [CalendarHaloItem], calendar: Calendar) -> [[CalendarHaloItem]] {
        var clusters: [[CalendarHaloItem]] = []
        for item in items.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            if let first = clusters.last?.first, item.start.timeIntervalSince(first.start) < clusterWindow,
                calendar.isDate(item.start, inSameDayAs: first.start)
            {
                clusters[clusters.count - 1].append(item)
            } else {
                clusters.append([item])
            }
        }
        return clusters
    }
}

/// Reads what Halo keeps from one event.
typealias CalendarEventLinkReader = @Sendable (CalendarOccurrence) async throws -> CalendarEventLinks

extension CalendarEventLinks {
    /// The library's reader: the event's series key, and its original date when it repeats (add-small-requests D1).
    static func reader(_ store: LocalStore) -> CalendarEventLinkReader {
        { event in
            guard let series = event.externalID else { return CalendarEventLinks() }
            return try await store.calendarLinks(
                seriesKey: series, occurrence: event.key.instance == .single ? nil : event.occurrenceDate)
        }
    }
}

extension CalendarEventLinks.Meeting {
    /// "Recorded in Halo · 42 min", or that Halo is recording it now.
    var recordedLine: String {
        if state == .recording || state == .paused { return "Halo is recording this event" }
        guard let durationMs, durationMs > 0 else { return "Recorded in Halo" }
        let minutes = max(1, Int((Double(durationMs) / 60_000).rounded()))
        let length = Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return "Recorded in Halo · \(length)"
    }
}
