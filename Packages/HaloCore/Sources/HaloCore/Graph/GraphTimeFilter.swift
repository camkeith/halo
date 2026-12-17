import Foundation

/// The time recorded for one eligible graph observation or assertion. A point is distinct from an empty interval.
/// Source and retained-revision eligibility are evaluated by the graph store before projecting this time.
public enum GraphEvidenceTime: Equatable, Sendable {
    case point(Date)
    case interval(start: Date, end: Date?)
}

public enum GraphTimeFilter: Equatable, Sendable {
    /// A half-open range, or All time when its bounds are nil.
    case during(DateInterval?)
    /// The exact instant of the end handle, independent of the start handle and viewing zone.
    case asOf(Date)

    public func includes(_ evidence: GraphEvidenceTime) -> Bool {
        if case .interval(let start, let end?) = evidence, start >= end { return false }
        switch (self, evidence) {
        case (.during(nil), _):
            return true
        case (.during(let range?), .point(let point)):
            return range.start <= point && point < range.end
        case (.during(let range?), .interval(let start, let end)):
            return range.start < range.end && start < range.end && (end.map { range.start < $0 } ?? true)
        case (.asOf(let at), .point(let point)):
            return point == at
        case (.asOf(let at), .interval(let start, let end)):
            return start <= at && (end.map { at < $0 } ?? true)
        }
    }
}
