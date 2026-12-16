import Foundation

/// How a collection is drawn (design.md D4). Option-Command-1 to Option-Command-5 in this order; Board and Graph
/// arrive with their own changes, so no section offers them yet.
public enum LibraryViewMode: String, CaseIterable, Hashable, Sendable {
    case timeline
    case list
    case calendar
    case board
    case graph

    public var title: String {
        switch self {
        case .timeline: "Timeline"
        case .list: "List"
        case .calendar: "Calendar"
        case .board: "Board"
        case .graph: "Graph"
        }
    }

    public var systemImage: String {
        switch self {
        case .timeline: "list.bullet.below.rectangle"
        case .list: "tablecells"
        case .calendar: "calendar"
        case .board: "rectangle.split.3x1"
        case .graph: "point.3.connected.trianglepath.dotted"
        }
    }

    /// The digit of the mode's Option-Command chord.
    public var menuDigit: Int { Self.allCases.firstIndex(of: self)! + 1 }

    /// The D4 applicability table, restricted to what this build ships. Home's and Meetings' Calendar mode retired
    /// when Calendar became its own section, which draws its own views and offers no library mode
    /// (add-calendar-views D2). The `calendar` case stays so Board and Graph keep their digits.
    public static func modes(for section: LibrarySection) -> [LibraryViewMode] {
        switch section {
        case .home, .meetings, .notes, .dictations: [.timeline, .list]
        case .calendar: []
        default: [.list]
        }
    }

    /// Timeline where it applies, otherwise List.
    public static func defaultMode(for section: LibrarySection) -> LibraryViewMode {
        modes(for: section).contains(.timeline) ? .timeline : .list
    }
}

/// The last mode per section, stored under `library.mode.<section>` (D4). Tests pass `UserDefaults(suiteName:)`.
public struct ViewModeMemory {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public static func key(for section: LibrarySection) -> String { "library.mode.\(section.rawValue)" }

    /// The stored mode when it still applies to the section, otherwise the section's default.
    public func mode(for section: LibrarySection) -> LibraryViewMode {
        guard let raw = defaults.string(forKey: Self.key(for: section)), let mode = LibraryViewMode(rawValue: raw),
            LibraryViewMode.modes(for: section).contains(mode)
        else { return LibraryViewMode.defaultMode(for: section) }
        return mode
    }

    /// Remembers `mode` for `section` when it applies there.
    public func set(_ mode: LibraryViewMode, for section: LibrarySection) {
        guard LibraryViewMode.modes(for: section).contains(mode) else { return }
        defaults.set(mode.rawValue, forKey: Self.key(for: section))
    }
}
