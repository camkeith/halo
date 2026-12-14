import Foundation

/// What the Diagnostics window shows (design.md D11), as values with their accessibility strings. The App maps
/// the health report, model readiness and the speech status to it.
public struct DiagnosticsViewState: Sendable, Equatable {
    public struct Section: Sendable, Equatable, Identifiable {
        public var title: String
        public var rows: [Row]
        public var id: String { title }

        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        /// The check's code, as in the report ("microphone", "typing").
        public var id: String
        public var name: String
        public var status: HealthStatus
        /// The state in words ("Allowed", "Clipboard only").
        public var words: String
        /// A ready model's provenance hallmark, the same one onboarding shows ("on this Mac · SHA-256 315ba01f").
        public var hallmark: String?
        /// One line on what does not work, only when the check is not ready.
        public var consequence: String?
        public var fix: Fix?

        public init(
            id: String, name: String, status: HealthStatus, words: String, hallmark: String? = nil,
            consequence: String? = nil, fix: Fix? = nil
        ) {
            self.id = id
            self.name = name
            self.status = status
            self.words = words
            self.hallmark = hallmark
            self.consequence = consequence
            self.fix = fix
        }

        public var accessibilityLabel: String { name }

        /// "Clipboard only. Halo copies your words; you press ⌘V."; "Ready, on this Mac · SHA-256 315ba01f".
        public var accessibilityValue: String {
            let value = hallmark.map { "\(words), \($0)" } ?? words
            guard let consequence else { return value }
            return "\(value). \(consequence)"
        }
    }

    /// At most one fix per row; `id` is passed back to `DiagnosticsActions.fix`.
    public struct Fix: Sendable, Equatable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// Permissions, Keyboard, Models and speech, System.
    public var sections: [Section]
    public var checkedAt: Date

    public init(sections: [Section], checkedAt: Date) {
        self.sections = sections
        self.checkedAt = checkedAt
    }

    public static let sectionTitles = ["Permissions", "Keyboard", "Models and speech", "System"]

    /// "Checked at 2:02:31 PM" on a 12-hour Mac, "Checked at 14:02:31" on a 24-hour one, in the Mac's time zone.
    public var checkedAtText: String { checkedAtText(locale: .autoupdatingCurrent, timeZone: .current) }

    /// The footer in `locale`'s hour cycle (and the Mac's 24-hour setting, which the current locale carries).
    public func checkedAtText(locale: Locale, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle().hour(.defaultDigits(amPM: .abbreviated)).minute(.twoDigits).second(.twoDigits)
        style.locale = locale
        style.timeZone = timeZone
        // ICU puts a narrow no-break space before the day period; the footer reads a plain space.
        let time = checkedAt.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
        return "Checked at \(time)"
    }

    public var copyReportTitle: String { "Copy Report" }
}

/// The Diagnostics window's actions; defaults do nothing, for fixtures.
public struct DiagnosticsActions: Sendable {
    public var fix: @MainActor @Sendable (String) -> Void
    public var copyReport: @MainActor @Sendable () -> Void

    public init(
        fix: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        copyReport: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.fix = fix
        self.copyReport = copyReport
    }
}
