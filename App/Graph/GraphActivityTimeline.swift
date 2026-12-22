import Foundation
import HaloCore
import HaloUI

/// Bins evidence already authorized for one committed Graph presentation.
nonisolated struct GraphActivityTimeline: Sendable {
    private let observedBounds: DateInterval?
    let buckets: [GraphTimeStripBucket]

    @concurrent static func build(snapshot: GraphSnapshot, calendar: Calendar) async throws -> Self {
        let calendar = Calendar.gregorian(matching: calendar)
        let cutoff: Date? = if case .asOf(let instant) = snapshot.time { instant } else { nil }
        var earliest: Date?
        var latest: Date?
        for (i, proof) in snapshot.proofs.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            if let cutoff, proof.observedAt > cutoff { continue }
            if proof.source == .owner { continue }
            earliest = min(earliest ?? proof.observedAt, proof.observedAt)
            latest = max(latest ?? proof.observedAt, proof.observedAt)
        }
        guard let earliest, let latest, let last = calendar.dateInterval(of: .day, for: latest) else {
            return Self(observedBounds: nil, buckets: [])
        }
        let first = calendar.startOfDay(for: earliest)
        let span = calendar.dateComponents([.day], from: first, to: last.end).day ?? 1
        let daysPerBucket = max(1, (span + 63) / 64)
        var counts: [Int: (notes: Int, meetings: Int)] = [:]
        // The projection visits each eligible evidence ID once, irrespective of the number of endpoints.
        for (i, proof) in snapshot.proofs.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            if let cutoff, proof.observedAt > cutoff { continue }
            let date = calendar.startOfDay(for: proof.observedAt)
            guard let day = calendar.dateComponents([.day], from: first, to: date).day else { continue }
            let bin = day / daysPerBucket
            switch proof.source {
            case .owner, .calendar, nil: continue
            case .note: counts[bin, default: (0, 0)].notes += 1
            case .meeting: counts[bin, default: (0, 0)].meetings += 1
            }
        }
        let buckets: [GraphTimeStripBucket] = counts.sorted(by: { $0.key < $1.key }).compactMap { bin, count in
            guard let start = calendar.date(byAdding: .day, value: bin * daysPerBucket, to: first),
                let end = calendar.date(byAdding: .day, value: daysPerBucket, to: start)
            else { return nil }
            return GraphTimeStripBucket(
                interval: DateInterval(start: start, end: min(end, last.end)), notes: count.notes,
                meetings: count.meetings)
        }
        return Self(observedBounds: DateInterval(start: first, end: last.end), buckets: buckets)
    }

    func extent(for filter: GraphTimeFilter, now: Date, calendar: Calendar) -> DateInterval {
        let calendar = Calendar.gregorian(matching: calendar)
        let selection: DateInterval?
        switch filter {
        case .during(let range): selection = range
        case .asOf(let end):
            let start = calendar.date(byAdding: .day, value: -7, to: end) ?? end
            selection = DateInterval(start: start, end: end)
        }
        let bounds =
            selection ?? observedBounds ?? DateRangePreset.last30Days.interval(now: now, calendar: calendar)
            ?? DateInterval(start: now.addingTimeInterval(-1), end: now)
        let start = min(bounds.start, observedBounds?.start ?? bounds.start)
        let end = max(bounds.end, observedBounds?.end ?? bounds.end)
        return DateInterval(
            start: calendar.date(byAdding: .day, value: -1, to: start) ?? start,
            end: calendar.date(byAdding: .day, value: 1, to: end) ?? end)
    }
}
