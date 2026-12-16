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
/// Titles are folded once into one flat buffer when the matcher is built, so a keystroke only scores, and only the
/// best `limit` matches are kept in order (no sort of every match), which holds the budget in Debug builds too.
public struct TitleMatcher: Sendable {
    /// The ordering of one match, in plain values so comparing two never copies a title.
    private struct Key {
        let score: Int
        let length: Int
        let createdAt: Double
        let index: Int
    }

    private let candidates: [TitleCandidate]
    private let lengths: [Int]
    private let created: [Double]
    /// Every folded title back to back; title `i` is `scalars[starts[i]..<starts[i + 1]]`.
    private let scalars: [UInt32]
    private let wordStart: [Bool]
    private let starts: [Int]
    private let longest: Int

    public init(_ candidates: [TitleCandidate]) {
        var scalars: [UInt32] = []
        var wordStart: [Bool] = []
        var starts: [Int] = [0]
        starts.reserveCapacity(candidates.count + 1)
        var longest = 0
        for candidate in candidates {
            let folded = Self.fold(candidate.title)
            var previousIsWord = false
            for scalar in folded {
                let isWord = Unicode.Scalar(scalar).map { CharacterSet.alphanumerics.contains($0) } ?? false
                wordStart.append(isWord && !previousIsWord)
                previousIsWord = isWord
            }
            scalars += folded
            starts.append(scalars.count)
            longest = max(longest, folded.count)
        }
        scalars.append(0)  // sentinels, outside every title's range
        wordStart.append(false)
        self.candidates = candidates
        lengths = candidates.map(\.title.count)
        created = candidates.map(\.createdAt.timeIntervalSinceReferenceDate)
        self.scalars = scalars
        self.wordStart = wordStart
        self.starts = starts
        self.longest = longest
    }

    /// The matching candidates, best first. An empty query matches every candidate, newest first.
    public func rank(_ query: String, limit: Int = .max) -> [TitleCandidate] {
        let needle = Self.fold(query.trimmingCharacters(in: .whitespaces))
        let byRecency = needle.isEmpty
        let candidates = candidates
        func precedes(_ lhs: Key, _ rhs: Key) -> Bool {
            if !byRecency {
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.length != rhs.length { return lhs.length < rhs.length }
            }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return candidates[lhs.index].id < candidates[rhs.index].id
        }
        guard limit > 0 else { return [] }
        // Two DP rows, reused for every title, so a keystroke allocates once.
        let rows = UnsafeMutablePointer<Int>.allocate(capacity: 2 * longest + 1)
        defer { rows.deallocate() }
        // With a limit below the candidate count, `top` holds the best `limit` so far, in order; otherwise every
        // match is collected and sorted once.
        let bounded = limit < candidates.count
        var top: [Key] = []
        // The buffers end in a sentinel, so their base addresses exist even when every title is empty.
        let query = needle + [0]
        query.withUnsafeBufferPointer { query in
            scalars.withUnsafeBufferPointer { scalars in
                wordStart.withUnsafeBufferPointer { wordStart in
                    for index in 0..<candidates.count {
                        let start = starts[index]
                        guard
                            let score = Self.score(
                                query.baseAddress!, needle.count, scalars.baseAddress! + start,
                                wordStart.baseAddress! + start, starts[index + 1] - start, rows)
                        else { continue }
                        let key = Key(score: score, length: lengths[index], createdAt: created[index], index: index)
                        guard bounded else {
                            top.append(key)
                            continue
                        }
                        if top.count == limit, let last = top.last, !precedes(key, last) { continue }
                        var low = 0
                        var high = top.count
                        while low < high {
                            let middle = (low + high) / 2
                            if precedes(top[middle], key) { low = middle + 1 } else { high = middle }
                        }
                        top.insert(key, at: low)
                        if top.count > limit { top.removeLast() }
                    }
                }
            }
        }
        if !bounded { top.sort(by: precedes) }
        return top.map { candidates[$0.index] }
    }

    /// The score of `query` in `title`, or nil when it is not a subsequence.
    public static func score(_ query: String, in title: String) -> Int? {
        let matcher = TitleMatcher([TitleCandidate(id: "", title: title, createdAt: .distantPast)])
        return matcher.scoreOfFirst(query)
    }

    private func scoreOfFirst(_ query: String) -> Int? {
        let needle = Self.fold(query.trimmingCharacters(in: .whitespaces)) + [0]
        let rows = UnsafeMutablePointer<Int>.allocate(capacity: 2 * longest + 1)
        defer { rows.deallocate() }
        return needle.withUnsafeBufferPointer { needle in
            scalars.withUnsafeBufferPointer { title in
                wordStart.withUnsafeBufferPointer { wordStart in
                    Self.score(
                        needle.baseAddress!, needle.count - 1, title.baseAddress!, wordStart.baseAddress!, starts[1],
                        rows)
                }
            }
        }
    }

    static func fold(_ text: String) -> [UInt32] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars.map(\.value)
    }

    /// Dynamic programming over (query index, title index): the best score with query character i matched at
    /// title position j, keeping the best of the earlier positions as a running maximum. `rows` holds at least
    /// twice the title's length. Raw pointers, `while` loops and no generic `max` keep a keystroke inside the budget
    /// in unoptimized (Debug) builds as well, where buffer subscripts and range iterators are not inlined.
    private static func score(
        _ query: UnsafePointer<UInt32>, _ m: Int, _ title: UnsafePointer<UInt32>, _ wordStart: UnsafePointer<Bool>,
        _ n: Int, _ rows: UnsafeMutablePointer<Int>
    ) -> Int? {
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
        var previous = rows  // the previous row
        var current = rows + n
        var i = 0
        while i < m {
            let wanted = query[i]
            var bestBefore = impossible  // best of the previous row at k < j - 1
            j = 0
            while j < n {
                if i > 0 && j >= 2 && previous[j - 2] > bestBefore { bestBefore = previous[j - 2] }
                if title[j] != wanted {
                    current[j] = impossible
                } else {
                    let bonus = wordStart[j] ? 3 : 0
                    if i == 0 {
                        current[j] = bonus
                    } else {
                        let left = j >= 1 ? previous[j - 1] : impossible
                        let adjacent = left > impossible ? left + 2 : impossible
                        let best = adjacent > bestBefore ? adjacent : bestBefore
                        current[j] = best > impossible ? best + bonus : impossible
                    }
                }
                j += 1
            }
            swap(&previous, &current)
            i += 1
        }
        var best = impossible
        j = 0
        while j < n {
            if previous[j] > best { best = previous[j] }
            j += 1
        }
        guard best > impossible else { return nil }
        var isPrefix = true
        i = 0
        while i < m {
            if title[i] != query[i] {
                isPrefix = false
                break
            }
            i += 1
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
