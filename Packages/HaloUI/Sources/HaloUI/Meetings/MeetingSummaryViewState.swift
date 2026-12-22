import Foundation
import HaloCore

/// The proof behind one machine-written line: a moment of the transcript. With no segments the transcript changed and
/// the words can no longer be checked, so it neither plays nor jumps.
public struct MeetingSummaryAnchor: Equatable, Sendable, Identifiable {
    public var id: String
    /// The transcript rows it marks.
    public var segmentIDs: [String]
    public var startMilliseconds: Int
    /// "Others: We ship on Friday.", the hover text; nil when unavailable.
    public var quote: String?

    public init(id: String, segmentIDs: [String], startMilliseconds: Int, quote: String?) {
        self.id = id
        self.segmentIDs = segmentIDs
        self.startMilliseconds = startMilliseconds
        self.quote = quote
    }

    public var isAvailable: Bool { !segmentIDs.isEmpty }
    public var time: String { MeetingViewState.time(startMilliseconds) }
    public var help: String { quote ?? MeetingSummaryViewState.citationUnavailable }
    public var accessibilityLabel: String {
        // The quote's speaker is isolated for drawing; VoiceOver speaks it without the isolates.
        isAvailable
            ? "Play from \(time). \(MeetingSpeakerNames.withoutIsolates(quote ?? ""))"
            : "\(time). \(MeetingSummaryViewState.citationUnavailable)"
    }
}

public struct MeetingSummaryLineState: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    /// The person rewrote it, so it reads in the human face.
    public var isReworded: Bool
    public var anchors: [MeetingSummaryAnchor]

    public init(id: String, text: String, isReworded: Bool = false, anchors: [MeetingSummaryAnchor]) {
        self.id = id
        self.text = text
        self.isReworded = isReworded
        self.anchors = anchors
    }
}

public enum MeetingActionStatus: String, Sendable, CaseIterable {
    case open, waiting, done

    public var title: String {
        switch self {
        case .open: "To do"
        case .waiting: "Waiting"
        case .done: "Done"
        }
    }
}

public struct MeetingActionState: Equatable, Sendable, Identifiable {
    public var line: MeetingSummaryLineState
    public var status: MeetingActionStatus
    public var owner: String?
    /// The words that were said, "by Friday".
    public var duePhrase: String?
    /// `yyyy-MM-dd`.
    public var dueDay: String?

    public init(
        line: MeetingSummaryLineState, status: MeetingActionStatus = .open, owner: String? = nil,
        duePhrase: String? = nil, dueDay: String? = nil
    ) {
        self.line = line
        self.status = status
        self.owner = owner
        self.duePhrase = duePhrase
        self.dueDay = dueDay
    }

    public var id: String { line.id }

    /// "Fri, Dec 18", else the spoken phrase in quotes, else nil.
    public func dueLabel(locale: Locale = .autoupdatingCurrent) -> String? {
        guard let date = Self.date(dueDay) else { return duePhrase.map { "\u{201C}\($0)\u{201D}" } }
        return date.formatted(
            Date.FormatStyle(locale: locale).weekday(.abbreviated).month(.abbreviated).day())
    }

    public static func date(_ day: String?) -> Date? {
        let parts = (day ?? "").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    public static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Days are stored as Gregorian dates and shown in the Mac's own zone.
    private static var calendar: Calendar { Calendar(identifier: .gregorian) }
}

/// What a person can do with a summary. The App routes each case to the summarizer, the store or the player.
public enum MeetingSummaryAction: Equatable, Sendable {
    case summarize(template: String)
    case cancel
    case openModels
    case edit(id: String, text: String)
    case setOwner(id: String, String?)
    case setDueDay(id: String, String?)
    case setStatus(id: String, MeetingActionStatus)
    case remove(id: String)
    /// Takes suggestions on as action items.
    case add(ids: [String])
    /// Turns a suggestion down.
    case dismiss(id: String)
    case play(MeetingSummaryAnchor)
    case exportMarkdown
    case exportPDF
}

/// The Summary tab of a finished meeting (DESIGN.md Meeting detail).
public struct MeetingSummaryViewState: Equatable, Sendable {
    public struct Template: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// A summary being written, over any earlier one.
    public struct Progress: Equatable, Sendable {
        public var text: String
        public var detail: String?
        /// The model is at work, so the mark moves. False while the summary waits.
        public var isWriting: Bool

        public init(text: String, detail: String? = nil, isWriting: Bool = false) {
            self.text = text
            self.detail = detail
            self.isWriting = isWriting
        }
    }

    /// One sentence, why, and at most one button.
    public struct Notice: Equatable, Sendable {
        public enum Button: Equatable, Sendable {
            case summarize, tryAgain, summarizeAgain, openModels

            public var title: String {
                switch self {
                case .summarize: "Summarize"
                case .tryAgain: "Try Again"
                case .summarizeAgain: "Summarize Again"
                case .openModels: "Open Models\u{2026}"
                }
            }
        }

        public var text: String
        public var detail: String?
        public var status: HealthStatus
        public var button: Button?

        public init(text: String, detail: String? = nil, status: HealthStatus = .info, button: Button? = nil) {
            self.text = text
            self.detail = detail
            self.status = status
            self.button = button
        }
    }

    public struct Topic: Equatable, Sendable, Identifiable {
        public var heading: String
        public var lines: [MeetingSummaryLineState]
        public var id: String { heading }

        public init(heading: String, lines: [MeetingSummaryLineState]) {
            self.heading = heading
            self.lines = lines
        }
    }

    public struct Content: Equatable, Sendable {
        public var overview: [MeetingSummaryLineState]
        public var decisions: [MeetingSummaryLineState]
        /// What the person added.
        public var actions: [MeetingActionState]
        /// What Halo found and nobody has added or dismissed. Exports leave these out.
        public var suggestions: [MeetingActionState]
        public var topics: [Topic]
        public var hallmark: String

        public var isEmpty: Bool {
            overview.isEmpty && decisions.isEmpty && actions.isEmpty && suggestions.isEmpty && topics.isEmpty
        }

        public init(
            overview: [MeetingSummaryLineState], decisions: [MeetingSummaryLineState], actions: [MeetingActionState],
            suggestions: [MeetingActionState] = [], topics: [Topic], hallmark: String
        ) {
            self.overview = overview
            self.decisions = decisions
            self.actions = actions
            self.suggestions = suggestions
            self.topics = topics
            self.hallmark = hallmark
        }
    }

    public var progress: Progress?
    public var notice: Notice?
    public var content: Content?
    public var templates: [Template]
    /// The template the shown summary used, or the one a new summary will use.
    public var template: String
    /// The Summarize Again menu and ⌘⇧↩.
    public var canSummarize: Bool
    /// A dictation, a recording or missing audio keeps a citation from playing; it still jumps.
    public var audioKept: Bool

    public init(
        progress: Progress? = nil, notice: Notice? = nil, content: Content? = nil, templates: [Template] = [],
        template: String = "general", canSummarize: Bool = true, audioKept: Bool = true
    ) {
        self.progress = progress
        self.notice = notice
        self.content = content
        self.templates = templates
        self.template = template
        self.canSummarize = canSummarize
        self.audioKept = audioKept
    }

    public static let citationUnavailable = "The transcript changed here, so Halo can't show the words behind this."
    /// The person removed or dismissed every line.
    public static let nothing = "There is nothing in this summary."
    public static let suggestionsCaution =
        "Halo can miss or misread tasks. Check the words, then add the ones you want to keep."

    /// "on this Mac · Qwen3.5-9B · 12.4 s · 14:02".
    public static func hallmark(
        model: String, milliseconds: Int, at date: Date, timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let seconds = String(format: "%.1f s", Double(milliseconds) / 1_000)
        return "on this Mac \u{00B7} \(model) \u{00B7} \(seconds) \u{00B7} "
            + MeetingViewState.clock(date, timeZone, locale)
    }
}
