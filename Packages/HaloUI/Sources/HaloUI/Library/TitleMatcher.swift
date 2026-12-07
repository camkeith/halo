import Foundation

/// A title the palette or the switcher can match.
public struct TitleCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let createdAt: Date

    public init(id: String, title: String, createdAt: Date) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
    }
}

/// Case- and diacritic-insensitive subsequence matching over titles (design.md D10). Score: +3 for each matched
/// character at a word start, +2 for each matched character right after the previous one, +5 when the whole query
/// is a prefix of the title; the best alignment counts. Ties go to the shorter title, then the newer, then the id.
/// Titles are folded once when the matcher is built, so a keystroke only scores.
public struct TitleMatcher: Sendable {
    private struct Entry: Sendable {
        let candidate: TitleCandidate
        let scalars: [UInt32]
        let wordStart: [Bool]
        let length: Int
    }

    private let entries: [Entry]

    public init(_ candidates: [TitleCandidate]) {
        entries = candidates.map { candidate in
            let scalars = Self.fold(candidate.title)
            var wordStart: [Bool] = []
            wordStart.reserveCapacity(scalars.count)
            var previousIsWord = false
            for scalar in scalars {
                let isWord = Unicode.Scalar(scalar).map { CharacterSet.alphanumerics.contains($0) } ?? false
                wordStart.append(isWord && !previousIsWord)
                previousIsWord = isWord
            }
            return Entry(candidate: candidate, scalars: scalars, wordStart: wordStart, length: candidate.title.count)
        }
    }

    /// The matching candidates, best first. An empty query matches every candidate, newest first.
    public func rank(_ query: String, limit: Int = .max) -> [TitleCandidate] {
        let needle = Self.fold(query.trimmingCharacters(in: .whitespaces))
        let entries = entries
        let longest = entries.lazy.map(\.scalars.count).max() ?? 0
        // Two DP rows, reused for every title, so a keystroke allocates once.
        let rows = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(2 * longest, 1))
        defer { rows.deallocate() }
        var scored: [(score: Int, index: Int)] = []
        needle.withUnsafeBufferPointer { needle in
            for (index, entry) in entries.enumerated() {
                let score = entry.scalars.withUnsafeBufferPointer { title in
                    entry.wordStart.withUnsafeBufferPointer { wordStart in
                        Self.score(needle, title, wordStart, rows)
                    }
                }
                if let score { scored.append((score, index)) }
            }
        }
        scored.sort { lhs, rhs in
            let left = entries[lhs.index]
            let right = entries[rhs.index]
            if needle.isEmpty {
                if left.candidate.createdAt != right.candidate.createdAt {
                    return left.candidate.createdAt > right.candidate.createdAt
                }
                return left.candidate.id < right.candidate.id
            }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if left.length != right.length { return left.length < right.length }
            if left.candidate.createdAt != right.candidate.createdAt {
                return left.candidate.createdAt > right.candidate.createdAt
            }
            return left.candidate.id < right.candidate.id
        }
        return scored.prefix(limit).map { entries[$0.index].candidate }
    }

    /// The score of `query` in `title`, or nil when it is not a subsequence.
    public static func score(_ query: String, in title: String) -> Int? {
        let matcher = TitleMatcher([TitleCandidate(id: "", title: title, createdAt: .distantPast)])
        return matcher.rank(query).isEmpty ? nil : matcher.scoreOfFirst(query)
    }

    private func scoreOfFirst(_ query: String) -> Int? {
        guard let entry = entries.first else { return nil }
        let rows = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(2 * entry.scalars.count, 1))
        defer { rows.deallocate() }
        return Self.fold(query).withUnsafeBufferPointer { needle in
            entry.scalars.withUnsafeBufferPointer { title in
                entry.wordStart.withUnsafeBufferPointer { Self.score(needle, title, $0, rows) }
            }
        }
    }

    static func fold(_ text: String) -> [UInt32] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars.map(\.value)
    }

    /// Dynamic programming over (query index, title index): the best score with query character i matched at
    /// title position j, keeping the best of the earlier positions as a running maximum. `rows` holds at least
    /// twice the title's length.
    private static func score(
        _ query: UnsafeBufferPointer<UInt32>, _ title: UnsafeBufferPointer<UInt32>,
        _ wordStart: UnsafeBufferPointer<Bool>, _ rows: UnsafeMutableBufferPointer<Int>
    ) -> Int? {
        let m = query.count
        let n = title.count
        if m == 0 { return 0 }
        guard m <= n else { return nil }
        // A cheap subsequence check first rejects most titles.
        var next = 0
        var j = 0
        while j < n && next < m {
            if title[j] == query[next] { next += 1 }
            j += 1
        }
        guard next == m else { return nil }

        let impossible = Int.min / 2
        var previous = 0  // offset of the previous row in `rows`
        var current = n
        for i in 0..<m {
            let wanted = query[i]
            var bestBefore = impossible  // best of the previous row at k < j - 1
            for j in 0..<n {
                if i > 0 && j >= 2 { bestBefore = max(bestBefore, rows[previous + j - 2]) }
                guard title[j] == wanted else {
                    rows[current + j] = impossible
                    continue
                }
                let bonus = wordStart[j] ? 3 : 0
                if i == 0 {
                    rows[current + j] = bonus
                } else {
                    let left = j >= 1 ? rows[previous + j - 1] : impossible
                    let adjacent = left > impossible ? left + 2 : impossible
                    let best = max(adjacent, bestBefore)
                    rows[current + j] = best > impossible ? best + bonus : impossible
                }
            }
            swap(&previous, &current)
        }
        var best = impossible
        for j in 0..<n { best = max(best, rows[previous + j]) }
        guard best > impossible else { return nil }
        var isPrefix = true
        for i in 0..<m where title[i] != query[i] {
            isPrefix = false
            break
        }
        return best + (isPrefix ? 5 : 0)
    }
}

/// One node of the tag tree. A parent implied by a path (`project` for `project/halo`) has no tag id.
public struct TagNode: Equatable, Sendable, Identifiable {
    public let path: String
    public let name: String
    public let tagID: String?
    public let noteCount: Int
    public let children: [TagNode]

    public var id: String { path }
}

/// Builds the sidebar's tag tree from stored paths; parents are implied, as in Obsidian (design.md D11).
public enum TagTree {
    public static func build(_ tags: [LibraryTag]) -> [TagNode] {
        let byKey = Dictionary(tags.map { (Lens.key($0.path), $0) }, uniquingKeysWith: { first, _ in first })
        return nodes(under: nil, tags.map(\.path), byKey)
    }

    private static func nodes(under parent: String?, _ paths: [String], _ tags: [String: LibraryTag]) -> [TagNode] {
        let depth = parent.map { $0.split(separator: "/").count } ?? 0
        var seen: [String: String] = [:]  // key of the child path, spelling first seen
        for path in paths {
            let segments = path.split(separator: "/").map(String.init)
            guard segments.count > depth else { continue }
            if let parent, Lens.key(segments.prefix(depth).joined(separator: "/")) != Lens.key(parent) { continue }
            let child = segments.prefix(depth + 1).joined(separator: "/")
            if seen[Lens.key(child)] == nil { seen[Lens.key(child)] = child }
        }
        return seen.values
            .map { path in
                let tag = tags[Lens.key(path)]
                // A stored tag's own spelling wins over a descendant's.
                let spelled = tag?.path ?? path
                return TagNode(
                    path: spelled, name: String(spelled.split(separator: "/").last ?? ""), tagID: tag?.id,
                    noteCount: tag?.noteCount ?? 0, children: nodes(under: path, paths, tags))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
