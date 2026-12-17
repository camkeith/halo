import Foundation
import HaloCore

/// Graph offers its own preset list while sharing fixed bounds with the library Lens.
enum GraphTimePreset: CaseIterable, Equatable {
    case last7Days, last30Days, last90Days, year, all

    func interval(now: Date, calendar: Calendar) -> DateInterval? {
        let calendar = Calendar.gregorian(matching: calendar)
        switch self {
        case .last7Days:
            return DateRangePreset.last7Days.interval(now: now, calendar: calendar)
        case .last30Days:
            return DateRangePreset.last30Days.interval(now: now, calendar: calendar)
        case .last90Days:
            guard let today = calendar.dateInterval(of: .day, for: now),
                let first = calendar.date(byAdding: .day, value: -89, to: today.start)
            else { return nil }
            return DateInterval(start: calendar.startOfDay(for: first), end: today.end)
        case .year:
            return calendar.dateInterval(of: .year, for: now)
        case .all:
            return nil
        }
    }
}

/// Produces the graph's two projections from the brush. During preview, only the canvas takes draft bounds.
/// The list, inspector and source navigation keep the committed projection.
struct GraphTimeStrip {
    enum Mode { case during, asOf }

    var mode: Mode
    var brush: TimeStripBrush

    var isPreviewing: Bool { brush.displayed != brush.selection }

    func canvasFilter(committedRange: DateInterval?) -> GraphTimeFilter {
        switch mode {
        case .during: .during(isPreviewing ? brush.displayed : committedRange)
        case .asOf: .asOf(brush.displayed.end)
        }
    }

    func committedFilter(committedRange: DateInterval?) -> GraphTimeFilter {
        switch mode {
        case .during: .during(committedRange)
        case .asOf: .asOf(brush.selection.end)
        }
    }
}
