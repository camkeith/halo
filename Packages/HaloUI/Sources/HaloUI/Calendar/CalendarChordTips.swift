/// The one-time view-chord tips for Apple Calendar habits (add-calendar-views D36), shown with the library notice.
public enum CalendarChordTip: String, CaseIterable, Sendable {
    /// ⌘1 to ⌘4 pressed while Calendar shows: the chord still selects its section.
    case viewChords = "calendar.tip.viewChords"
    /// ⌘T while no menu binds it: says where Today is and does nothing else.
    case today = "calendar.tip.today"

    public var text: String {
        switch self {
        case .viewChords: "To change the calendar view, use ⌃⌘1 to ⌃⌘4, or D, W, M and Y."
        case .today: "Today is T in Calendar."
        }
    }

    /// The notice for this tip; Back to Calendar only when the chord left Calendar.
    public func notice(leftCalendar: Bool = false) -> LibraryNotice {
        LibraryNotice(text: text, action: leftCalendar ? .backToCalendar : nil)
    }

    /// The section digits whose chords match Apple Calendar's Day to Year.
    public static let viewChordDigits = 1...4

    /// True while no change binds ⌘T (add-notes-editor's Today Note), so Calendar may answer it with the tip.
    public static func commandTIsFree(registry: LibrarySectionRegistry) -> Bool {
        LibraryShortcuts.table(registry: registry).first { $0.chord == KeyChord("t", .command) }?.status != .bound
    }
}
