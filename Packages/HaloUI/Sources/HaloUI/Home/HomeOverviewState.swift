import Foundation
import HaloCore

/// Everything Home's Overview draws, as one pure value (add-home-dashboard D3, D4). The App builds it from the
/// library snapshot, the open meeting, the attention list and one action item stream; nothing here reads a store, a
/// clock or a model, and every figure is counted from rows Halo still keeps. A part with nothing to say is nil or
/// empty, and the view draws neither it nor its heading.
public struct HomeOverviewState: Equatable, Sendable {
    /// The meeting being recorded or paused, named by the time it began, never by a running length: the window's
    /// clock moves once a minute, so a length would stand still and would count the pauses (D4).
    public struct LiveMeeting: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var startedAt: Date
        public var isPaused: Bool

        public init(id: String, title: String, startedAt: Date, isPaused: Bool) {
            self.id = id
            self.title = title
            self.startedAt = startedAt
            self.isPaused = isPaused
        }

        /// "Recording since 2:05 PM" or "Paused, started at 2:05 PM", in the Mac's hour cycle.
        public func line(calendar: Calendar) -> String {
            let time = LibraryFormat.time(startedAt, calendar: calendar)
            return isPaused ? "Paused, started at \(time)" : "Recording since \(time)"
        }
    }

    /// One cause that makes the status item say "Halo Needs Attention", with the sentence and the one button that
    /// leads to the fix. The App builds these from the same list the status menu reads (D5), so the two surfaces
    /// can never disagree.
    public struct AttentionRow: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String?
        public var status: HealthStatus
        /// Nil when the cause has no button (nothing to open).
        public var actionTitle: String?

        public init(id: String, title: String, detail: String?, status: HealthStatus, actionTitle: String?) {
            self.id = id
            self.title = title
            self.detail = detail
            self.status = status
            self.actionTitle = actionTitle
        }

        public var accessibilityLabel: String {
            [title, detail].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// An action item due today or earlier: the row Action items draws, plus its due words.
    public struct DueItem: Equatable, Sendable, Identifiable {
        public var row: ActionItemsViewState.Row
        /// "today", else the due day ("Fri, Dec 18").
        public var due: String
        public var id: String { row.id }

        public init(row: ActionItemsViewState.Row, due: String) {
            self.row = row
            self.due = due
        }

        /// "Weekly planning · Dec 18 · due Fri, Dec 18": the meeting's own day stands before it, so the word says
        /// which day is which.
        public var caption: String { "\(row.meeting) \u{00B7} due \(due)" }

        /// "Send the pricing deck, due today, Weekly planning · Dec 18".
        public var accessibilityLabel: String {
            "\(row.action.line.text), due \(due), \(row.meeting)"
        }
    }

    /// What happened while you were away, drawn in the morning until noon or until it is hidden (D3).
    public struct Yesterday: Equatable, Sendable {
        /// "12 dictations · 9 min · 2 meetings · 1 hr 14 min"; empty when nothing was made yesterday.
        public var figures: String
        /// Dictations Halo recovered yesterday, newest first, at most five.
        public var recovered: [LibraryItem]
        /// What Halo changed without being asked; empty until the organize work ships (`HomeOverviewSource`).
        public var changes: [String]

        public init(figures: String, recovered: [LibraryItem], changes: [String] = []) {
            self.figures = figures
            self.recovered = recovered
            self.changes = changes
        }

        public var isEmpty: Bool { figures.isEmpty && recovered.isEmpty && changes.isEmpty }
    }

    /// Today's own figures and the newest things made today.
    public struct Today: Equatable, Sendable {
        /// "14 dictations · 18 min · 2 meetings · 1 hr 5 min".
        public var figures: String
        /// The newest items made today, at most five, the live meeting left out.
        public var latest: [LibraryItem]
        /// How many more items today than `latest` holds.
        public var remaining: Int

        public init(figures: String, latest: [LibraryItem], remaining: Int) {
            self.figures = figures
            self.latest = latest
            self.remaining = remaining
        }
    }

    /// At most five rows per part, so a busy day still fits one screen (D3).
    public static let rowCap = 5
    /// Since yesterday is drawn before this hour of the person's own day.
    public static let morningEndsAtHour = 12

    public var header: HomeHeader
    public var offersTeachWords: Bool
    public var attention: [AttentionRow]
    public var liveMeeting: LiveMeeting?
    /// Always-on listening's lines in Now; empty until it ships (`HomeOverviewSource`).
    public var listening: [String]
    /// Halo has full calendar access and a now and next line to draw. The App passes the line itself to the view,
    /// because the events' keys are its own (D4).
    public var hasCalendarLine: Bool
    public var due: [DueItem]
    /// How many more items are due than `due` holds.
    public var dueRemaining: Int
    public var yesterday: Yesterday?
    public var today: Today?
    /// The library holds nothing at all: the keycap line stands alone with one sentence.
    public var isFirstRun: Bool
    /// Nothing was made today, but older items exist: one measured sentence instead of empty headings (D3).
    public var quiet: String?

    public init(
        header: HomeHeader, offersTeachWords: Bool = false, attention: [AttentionRow] = [],
        liveMeeting: LiveMeeting? = nil, hasCalendarLine: Bool = false, due: [DueItem] = [], dueRemaining: Int = 0,
        yesterday: Yesterday? = nil, today: Today? = nil, isFirstRun: Bool = false, quiet: String? = nil,
        listening: [String] = []
    ) {
        self.listening = listening
        self.header = header
        self.offersTeachWords = offersTeachWords
        self.attention = attention
        self.liveMeeting = liveMeeting
        self.hasCalendarLine = hasCalendarLine
        self.due = due
        self.dueRemaining = dueRemaining
        self.yesterday = yesterday
        self.today = today
        self.isFirstRun = isFirstRun
        self.quiet = quiet
    }

    /// Now is drawn when a meeting records, listening has a line or the calendar has one.
    public var showsNow: Bool { liveMeeting != nil || hasCalendarLine || !listening.isEmpty }

    /// Builds the page from what the window already holds. `now` and `calendar` are the window's stored clock and
    /// civil calendar, so midnight and noon move with them and no timer is added (D4).
    public static func make(
        snapshot: LibrarySnapshot, registry: LibrarySectionRegistry, header: HomeHeader,
        offersTeachWords: Bool = false, attention: [AttentionRow] = [], liveMeeting: LiveMeeting? = nil,
        hasCalendarLine: Bool = false, actions: [ActionItemsViewState.Row] = [], yesterdayHidden: Bool = false,
        now: Date, calendar: Calendar, source: any HomeOverviewSource = LibraryHomeSource()
    ) -> HomeOverviewState {
        let kinds = registry.kinds(in: .home)
        let items = snapshot.items(of: kinds).filter { $0.id != liveMeeting?.id || $0.kind != .meeting }
        let order = ItemKind.allCases.filter(kinds.contains)
        let startOfToday = calendar.startOfDay(for: now)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday

        let todayItems = items.filter { $0.createdAt >= startOfToday }
        let newest = todayItems.sorted(by: LibraryViewState.newestFirst)
        let today =
            newest.isEmpty
            ? nil
            : Today(
                figures: HomeFigures.line(todayItems, kinds: order, calendar: calendar),
                latest: Array(newest.prefix(rowCap)), remaining: max(0, newest.count - rowCap))

        let morning = calendar.component(.hour, from: now) < morningEndsAtHour
        var yesterday: Yesterday?
        if morning, !yesterdayHidden {
            let interval = DateInterval(start: startOfYesterday, end: startOfToday)
            let made = items.filter { $0.createdAt >= startOfYesterday && $0.createdAt < startOfToday }
            let part = Yesterday(
                figures: HomeFigures.line(made, kinds: order, calendar: calendar),
                recovered: Array(source.recovered(in: items, during: interval).prefix(rowCap)),
                changes: source.unattendedChanges(during: interval).lines)
            yesterday = part.isEmpty ? nil : part
        }

        let dated = dueToday(actions, now: now, calendar: calendar)
        let listening = source.listening(now: now).lines
        let silent =
            today == nil && yesterday == nil && dated.isEmpty && attention.isEmpty && liveMeeting == nil
            && !hasCalendarLine && listening.isEmpty
        return HomeOverviewState(
            header: header, offersTeachWords: offersTeachWords, attention: attention, liveMeeting: liveMeeting,
            hasCalendarLine: hasCalendarLine, due: Array(dated.prefix(rowCap)),
            dueRemaining: max(0, dated.count - rowCap), yesterday: yesterday, today: today,
            isFirstRun: items.isEmpty && liveMeeting == nil,
            quiet: silent ? quietLine(items, now: now, calendar: calendar) : nil, listening: listening)
    }

    /// Open and waiting action items whose due day is today or earlier, the oldest due day first, then by id, so the
    /// order never wobbles between reads. An item with only spoken due words and no day
    /// is left out: Halo cannot say it is due today.
    static func dueToday(_ rows: [ActionItemsViewState.Row], now: Date, calendar: Calendar) -> [DueItem] {
        let today = civilDay(now, calendar: calendar)
        return
            rows
            .filter { row in
                guard row.action.status != .done, let day = row.action.dueDay else { return false }
                return day <= today
            }
            .sorted { lhs, rhs in
                let left = lhs.action.dueDay ?? ""
                let right = rhs.action.dueDay ?? ""
                if left != right { return left < right }
                return lhs.id < rhs.id
            }
            .map { row in
                let day = row.action.dueDay ?? ""
                let label = row.action.dueLabel(locale: calendar.locale ?? .current) ?? day
                return DueItem(row: row, due: day == today ? "today" : label)
            }
    }

    /// A civil day as the action items store them, `yyyy-MM-dd`: always Gregorian, in the window's own zone. A Mac
    /// set to the Buddhist or Japanese calendar counts other years, and every item, or none, would read as due.
    static func civilDay(_ date: Date, calendar: Calendar) -> String {
        let parts = Calendar.gregorian(matching: calendar).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// "Nothing yet today. Your last dictation was Friday at 4:12 PM.", or the first half alone when there is no
    /// earlier dictation to name. The caller draws it only when no part has anything to say (D3).
    static func quietLine(_ items: [LibraryItem], now: Date, calendar: Calendar) -> String? {
        guard !items.isEmpty else { return nil }
        guard let last = items.filter({ $0.kind == .dictation }).max(by: { $0.createdAt < $1.createdAt }) else {
            return "Nothing yet today."
        }
        // "Today" and "Yesterday" head a day in the ledger; inside a sentence they are plain words.
        let header = LibraryFormat.dayHeader(last.createdAt, calendar: calendar, now: now)
        let day = header == "Today" || header == "Yesterday" ? header.lowercased() : header
        let time = LibraryFormat.time(last.createdAt, calendar: calendar)
        return "Nothing yet today. Your last dictation was \(day) at \(time)."
    }
}
