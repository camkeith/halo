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
        /// A symbol before the title, `arrow.up.forward.app` for a fix that leaves Halo.
        public var symbol: String?

        public init(id: String, title: String, symbol: String? = nil) {
            self.id = id
            self.title = title
            self.symbol = symbol
        }
    }

    /// Permissions, Keyboard, Models and speech, System.
    public var sections: [Section]
    public var checkedAt: Date
    /// Copy Report just put the report on the clipboard; the button reads "Copied" for a moment.
    public var copied: Bool

    public init(sections: [Section], checkedAt: Date, copied: Bool = false) {
        self.sections = sections
        self.checkedAt = checkedAt
        self.copied = copied
    }

    public static let sectionTitles = ["Permissions", "Keyboard", "Models and speech", "System"]

    /// "Checked at 2:02:31 PM" on a 12-hour Mac, "Checked at 14:02:31" on a 24-hour one: the Mac's hour cycle,
    /// locale and time zone (template `jmmss`).
    public var checkedAtText: String { checkedAtText(calendar: .autoupdatingCurrent) }

    /// `checkedAtText` in `calendar`'s locale and time zone, so tests pin both.
    public func checkedAtText(calendar: Calendar) -> String {
        "Checked at " + LibraryFormat.clockTime(checkedAt, template: "jmmss", calendar: calendar)
    }

    public var copyReportTitle: String { copied ? Self.copiedTitle : "Copy Report" }
    /// The confirmation after Copy Report, on the button and to VoiceOver.
    public static let copiedTitle = "Copied"
    /// How long the button reads "Copied".
    public static let copiedDuration: Duration = .seconds(2)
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
