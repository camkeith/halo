import Foundation

/// Lengths of time as the Overview writes them (add-home-dashboard D3): with their units, never in the colon form
/// the ledger columns use. The owner read "18:12" in the mock as a clock time, so a figure in running text says
/// "18 min" (2026-12-19). Seconds under a minute, whole minutes under an hour, hours and minutes above it; the
/// shown unit is rounded, and nothing is estimated.
public enum HomeFigures {
    /// "42 sec", "18 min", "3 hr 6 min". The calendar's locale writes the units.
    public static func duration(_ milliseconds: Int, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        let allowed: Set<Duration.UnitsFormatStyle.Unit> =
            switch milliseconds {
            case ..<60_000: [.seconds]
            case ..<3_600_000: [.minutes]
            default: [.hours, .minutes]
            }
        return Duration.milliseconds(max(0, milliseconds))
            .formatted(.units(allowed: allowed, width: .condensedAbbreviated).locale(locale))
    }

    /// One kind's part of a figure line: "14 dictations · 18 min", or the count alone when nothing was timed.
    /// Nil when the kind has nothing, so a line never names a kind with none (home-overview spec, Today and Latest).
    static func figure(_ kind: ItemKind, _ items: [LibraryItem], calendar: Calendar) -> String? {
        guard !items.isEmpty else { return nil }
        let milliseconds = items.reduce(0) { $0 + ($1.audioMilliseconds ?? 0) }
        let count = kind.count(items.count)
        guard milliseconds > 0 else { return count }
        return count + " \u{00B7} " + duration(milliseconds, calendar: calendar)
    }

    /// The kinds' parts joined with middle dots, in sidebar order; empty when every kind has nothing.
    static func line(_ items: [LibraryItem], kinds: [ItemKind], calendar: Calendar) -> String {
        kinds.compactMap { kind in figure(kind, items.filter { $0.kind == kind }, calendar: calendar) }
            .joined(separator: " \u{00B7} ")
    }
}
