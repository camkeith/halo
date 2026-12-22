import Foundation

/// Which speaker each line of a new pass belongs to when a track's segments are written again (add-meeting-speakers
/// D8), so names, people, joins and moved lines survive Redo. Pure; the store reads the old lines and writes the
/// answer.
enum MeetingSpeakerMap {
    /// A stored line of the track before the pass.
    struct OldLine: Equatable, Sendable {
        var startMs: Int
        var endMs: Int
        var speakerID: String?
        var moved: Bool
    }

    /// A line of the new pass, with its speaker index from the pass.
    struct NewLine: Equatable, Sendable {
        var startMs: Int
        var endMs: Int
        var speaker: Int?
    }

    enum Speaker: Equatable, Hashable, Sendable {
        /// A stored `meeting_speaker` row, kept.
        case existing(String)
        /// A speaker of the new pass that matched no stored row; the store adds one.
        case new(Int)
    }

    struct Assignment: Equatable, Sendable {
        var speaker: Speaker?
        var moved: Bool
    }

    /// One assignment per new line. When the new pass has speakers, they are matched one to one to the stored
    /// speakers by the greatest total time overlap of the lines the pass placed (moved lines left out); ties go to
    /// the lower `ordinals` value, then the lower index. Without speakers, each line keeps the stored speaker it
    /// overlaps most, when that covers at least half of it. Either way, a moved line then takes back every new line
    /// it covers by at least half.
    static func assign(old: [OldLine], new: [NewLine], ordinals: [String: Int]) -> [Assignment] {
        var assignments: [Assignment]
        if new.contains(where: { $0.speaker != nil }) {
            let matched = match(old: Lines(old.filter { !$0.moved }), new: new, ordinals: ordinals)
            assignments = new.map { line in
                Assignment(speaker: line.speaker.map { matched[$0].map(Speaker.existing) ?? .new($0) }, moved: false)
            }
        } else {
            let placed = Lines(old)
            assignments = new.map { line in
                let best = placed.overlaps(with: line).max { lhs, rhs in
                    lhs.value != rhs.value
                        ? lhs.value < rhs.value
                        : (ordinals[lhs.key] ?? .max, lhs.key) > (ordinals[rhs.key] ?? .max, rhs.key)
                }
                guard let best, best.value * 2 >= length(line) else { return Assignment(speaker: nil, moved: false) }
                return Assignment(speaker: .existing(best.key), moved: false)
            }
        }
        let moved = Lines(old.filter(\.moved))
        for (index, line) in new.enumerated() {
            let best = moved.overlaps(with: line).max { lhs, rhs in
                lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key
            }
            if let best, best.value * 2 >= length(line) {
                assignments[index] = Assignment(speaker: .existing(best.key), moved: true)
            }
        }
        return assignments
    }

    /// Greedy one to one matching of new speaker indexes to stored speaker ids by total overlap.
    private static func match(old: Lines, new: [NewLine], ordinals: [String: Int]) -> [Int: String] {
        var totals: [Int: [String: Int]] = [:]
        for line in new {
            guard let speaker = line.speaker else { continue }
            for (id, time) in old.overlaps(with: line) {
                totals[speaker, default: [:]][id, default: 0] += time
            }
        }
        var pairs = totals.flatMap { speaker, byID in byID.map { (speaker: speaker, id: $0.key, time: $0.value) } }
        pairs.sort { lhs, rhs in
            if lhs.time != rhs.time { return lhs.time > rhs.time }
            let (left, right) = (ordinals[lhs.id] ?? .max, ordinals[rhs.id] ?? .max)
            if left != right { return left < right }
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            return lhs.speaker < rhs.speaker
        }
        var matched: [Int: String] = [:]
        var taken: Set<String> = []
        for pair in pairs where matched[pair.speaker] == nil && !taken.contains(pair.id) {
            matched[pair.speaker] = pair.id
            taken.insert(pair.id)
        }
        return matched
    }

    /// Old lines with a speaker, by start, with the furthest end so far, so a new line finds the lines it overlaps
    /// without reading them all.
    private struct Lines {
        let lines: [OldLine]
        let reach: [Int]

        init(_ old: [OldLine]) {
            lines = old.filter { $0.speakerID != nil }.sorted { $0.startMs < $1.startMs }
            var furthest = Int.min
            reach = lines.map { line in
                furthest = max(furthest, max(line.endMs, line.startMs + 1))
                return furthest
            }
        }

        /// Total overlap of `line` with the old lines of each stored speaker; only speakers it overlaps.
        func overlaps(with line: NewLine) -> [String: Int] {
            let start = line.startMs
            let end = start + length(line)
            var low = 0
            var high = lines.count
            while low < high {
                let middle = (low + high) / 2
                if lines[middle].startMs < end { low = middle + 1 } else { high = middle }
            }
            var totals: [String: Int] = [:]
            var index = low - 1
            while index >= 0, reach[index] > start {
                let stored = lines[index]
                let time = overlap(start, end - start, stored.startMs, stored.endMs)
                if time > 0, let id = stored.speakerID { totals[id, default: 0] += time }
                index -= 1
            }
            return totals
        }
    }

    /// A line lasts at least 1 ms, so a zero-length line counts where its moment falls.
    private static func length(_ line: NewLine) -> Int { max(line.endMs - line.startMs, 1) }

    private static func overlap(_ start: Int, _ length: Int, _ otherStart: Int, _ otherEnd: Int) -> Int {
        max(0, min(start + length, max(otherEnd, otherStart + 1)) - max(start, otherStart))
    }
}
