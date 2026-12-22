import Foundation

/// Layout works on already eligible values. It cannot read the library or publish a frame.
public enum GraphLayout {
    public struct Node: Sendable {
        public let id: String
        public let activity: [Date]
        public let webPin: SIMD2<Double>?
        public let strataPinX: Double?

        public init(id: String, activity: [Date] = [], webPin: SIMD2<Double>? = nil, strataPinX: Double? = nil) {
            self.id = id
            self.activity = activity
            self.webPin = webPin
            self.strataPinX = strataPinX
        }
    }

    public struct Link: Sendable {
        public let source: String
        public let target: String

        public init(_ source: String, _ target: String) {
            self.source = min(source, target)
            self.target = max(source, target)
        }
    }

    public enum Mode: Sendable {
        case web
        case strata(rows: [String: Int])
    }

    public enum Band: Hashable, Sendable {
        case month(Date)
        case undated
    }

    public enum Phase: Sendable { case preview, commit }

    public struct SettlePlan: Sendable {
        public let activeIDs: Set<String>
        public let tickLimit: Int
    }

    public static let bandSpacing = 48.0

    public static func isValidPosition(_ point: SIMD2<Double>) -> Bool {
        validCoordinate(point.x) && validCoordinate(point.y)
    }

    private static func validCoordinate(_ value: Double) -> Bool { abs(value) <= 1e9 }

    public static func bands(nodes: [Node], end: Date, calendar: Calendar) -> [String: Band] {
        nodes.reduce(into: [:]) { result, node in
            let latest = node.activity.lazy.filter { $0 <= end }.max()
            let month = latest.flatMap { calendar.dateInterval(of: .month, for: $0)?.start }
            result[node.id] = month.map(Band.month) ?? .undated
        }
    }

    /// Number only occupied months, with Undated after the dated rows.
    public static func rows(for bands: [String: Band]) -> [String: Int] {
        let dated = Set(
            bands.values.compactMap { band in
                if case .month(let date) = band { return date }
                return nil
            }
        ).sorted()
        let byMonth = Dictionary(uniqueKeysWithValues: dated.enumerated().map { ($0.element, $0.offset) })
        return bands.mapValues { band in
            if case .month(let date) = band, let row = byMonth[date] { return row }
            return dated.count
        }
    }

    /// How many items one Strata band draws before it reports the rest as a count (add-graph-view O2).
    public static let bandLimit = 40

    /// What a Strata band draws and what it only counts.
    public struct BandContents: Equatable, Sendable {
        /// The ids drawn, at most `limit` in each band.
        public let shown: Set<String>
        /// Eligible items each band holds beyond the ones drawn. A band under the limit is absent.
        public let more: [Band: Int]

        public var hiddenCount: Int { more.values.reduce(0, +) }
    }

    /// Caps each band at `limit` items in `order`, which must be the caller's stable drawing order (Halo keeps
    /// pinned items and the focus first, then ranks a band by all connections, mentions included, and id). The items
    /// past the cap are counted per band, never dropped from the list or from Find: Graph as list stays complete
    /// within the same scope (D5).
    public static func bandContents(
        order: [String], bands: [String: Band], limit: Int = bandLimit
    ) -> BandContents {
        var counts: [Band: Int] = [:]
        var shown = Set<String>()
        var more: [Band: Int] = [:]
        for id in order {
            guard let band = bands[id] else { continue }
            let seen = counts[band, default: 0]
            counts[band] = seen + 1
            if seen < limit {
                shown.insert(id)
            } else {
                more[band, default: 0] += 1
            }
        }
        return BandContents(shown: shown, more: more)
    }

    /// Distance between two linked items at rest, and from a row's last drawn item to one shown past its cap.
    public static let restingDistance = 36.0

    /// Where items past the cap stand when Find or the list selects one: a step after the last drawn item of
    /// their own row. They share the point, because only the selected one is ever drawn. An item whose band draws
    /// nothing has no row and gets no point.
    public static func overflowPoints(
        _ hidden: [String: Band], drawn: [String: Band], points: [String: SIMD2<Double>]
    ) -> [String: SIMD2<Double>] {
        guard !hidden.isEmpty else { return [:] }
        var ends: [Band: SIMD2<Double>] = [:]
        for (id, band) in drawn {
            guard let point = points[id] else { continue }
            if let end = ends[band], end.x >= point.x { continue }
            ends[band] = point
        }
        return hidden.compactMapValues { band in
            ends[band].map { SIMD2($0.x + restingDistance, $0.y) }
        }
    }

    public static func settlePlan(
        from previous: [String: Band], to next: [String: Band], links: [Link], phase: Phase
    ) -> SettlePlan? {
        guard phase == .commit else { return nil }
        let changed = Set(previous.keys).union(next.keys).filter { previous[$0] != next[$0] }
        guard !changed.isEmpty else { return nil }
        var active = Set(changed.filter { next[$0] != nil })
        for link in links {
            if changed.contains(link.source), next[link.target] != nil { active.insert(link.target) }
            if changed.contains(link.target), next[link.source] != nil { active.insert(link.source) }
        }
        return SettlePlan(activeIDs: active, tickLimit: 60)
    }

    public typealias Progress = @Sendable ([String: SIMD2<Double>]) async throws -> Void

    @concurrent public static func solve(
        nodes: [Node], links: [Link], mode: Mode, seed: UInt64 = 0,
        warm: [String: SIMD2<Double>] = [:], plan: SettlePlan? = nil,
        onProgress: Progress? = nil,
        wait: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> [String: SIMD2<Double>] {
        try await checkpoint(wait)
        // Inputs have stable, unique projection IDs; sort before all force reductions.
        let ordered = nodes.sorted { $0.id < $1.id }
        try await checkpoint(wait)
        let undatedRow: Double
        switch mode {
        case .web: undatedRow = 0
        case .strata(let rows): undatedRow = Double(rows.values.max() ?? -1) + 1
        }
        try await checkpoint(wait)
        var bodies: [Body] = []
        var points: [SIMD2<Double>] = []
        var indices: [String: Int] = [:]
        bodies.reserveCapacity(ordered.count)
        points.reserveCapacity(ordered.count)
        indices.reserveCapacity(ordered.count)
        for (index, node) in ordered.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            let body = Body(node: node, mode: mode, undatedRow: undatedRow, warm: warm[node.id], seed: seed, plan: plan)
            bodies.append(body)
            points.append(body.point)
            indices[node.id] = index
        }
        if let onProgress, !points.isEmpty {
            try await onProgress(positions(ordered, points, wait: wait))
        }
        try await checkpoint(wait)
        var uniquePairs = Set<SIMD2<Int>>()
        for (index, link) in links.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            guard let a = indices[link.source], let b = indices[link.target], a != b else { continue }
            uniquePairs.insert(SIMD2(a, b))
        }
        let pairs = uniquePairs.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        try await checkpoint(wait)
        var velocities = points.map { _ in SIMD2<Double>.zero }
        var alpha = 1.0
        let budget = plan?.tickLimit ?? 60
        if !points.isEmpty, bodies.contains(where: \.moves) {
            for tick in 0..<budget {
                try await checkpoint(wait)
                alpha *= 1 - 0.0228
                let tree = try await GraphForceTree.build(points, wait: wait)
                var forces = points.map { _ in SIMD2<Double>.zero }
                for index in points.indices where bodies[index].moves {
                    if index.isMultiple(of: 64) { try await checkpoint(wait) }
                    forces[index] = try tree.force(at: index) * alpha
                    if let anchor = bodies[index].anchor {
                        forces[index] += (anchor - points[index]) * (0.04 * alpha)
                    }
                }
                for (offset, pair) in pairs.enumerated() {
                    if offset.isMultiple(of: 256) { try await checkpoint(wait) }
                    let delta = points[pair.y] - points[pair.x]
                    let distance = (delta.x * delta.x + delta.y * delta.y).squareRoot()
                    let pull = delta * ((distance - restingDistance) / max(1, distance) * 0.08 * alpha)
                    forces[pair.x] += pull
                    forces[pair.y] -= pull
                }
                for i in points.indices where bodies[i].moves {
                    if i.isMultiple(of: 256) { try await checkpoint(wait) }
                    velocities[i] = (velocities[i] + forces[i]) * (1 - 0.4)
                    points[i] += velocities[i]
                    if let rowY = bodies[i].rowY { points[i].y = rowY }
                }
                if tick == 3, let onProgress {
                    try await onProgress(positions(ordered, points, wait: wait))
                    try await checkpoint(wait)
                }
            }
        }
        return try await positions(ordered, points, wait: wait)
    }

    private static func positions(
        _ ordered: [Node], _ points: [SIMD2<Double>], wait: @Sendable () async throws -> Void
    ) async throws -> [String: SIMD2<Double>] {
        var result: [String: SIMD2<Double>] = [:]
        result.reserveCapacity(ordered.count)
        for (index, node) in ordered.enumerated() {
            if index.isMultiple(of: 1024) { try await checkpoint(wait) }
            result[node.id] = points[index]
        }
        try await checkpoint(wait)
        return result
    }

    private struct Body {
        let point: SIMD2<Double>
        let anchor: SIMD2<Double>?
        let rowY: Double?
        let moves: Bool

        init(node: Node, mode: Mode, undatedRow: Double, warm: SIMD2<Double>?, seed: UInt64, plan: SettlePlan?) {
            let initial = warm.flatMap { GraphLayout.isValidPosition($0) ? $0 : nil }
            let seeded = Self.seeded(node.id, seed: seed)
            var start = initial ?? seeded
            let pinned: Bool
            switch mode {
            case .web:
                rowY = nil
                if let pin = node.webPin, GraphLayout.isValidPosition(pin) {
                    start = pin
                    pinned = true
                } else {
                    pinned = false
                }
            case .strata(let rows):
                let y = (rows[node.id].map(Double.init) ?? undatedRow) * bandSpacing
                rowY = y
                start.y = y
                if let x = node.strataPinX, GraphLayout.validCoordinate(x) {
                    start.x = x
                    pinned = true
                } else {
                    pinned = false
                }
            }
            point = start
            anchor = initial
            moves = !pinned && (plan?.activeIDs.contains(node.id) ?? true)
        }

        private static func seeded(_ id: String, seed: UInt64) -> SIMD2<Double> {
            var hash = 14_695_981_039_346_656_037 ^ seed
            for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
            hash ^= hash >> 33
            hash = hash &* 0xff51_afd7_ed55_8ccd
            hash ^= hash >> 33
            return SIMD2(Double(hash & 0xffff), Double((hash >> 32) & 0xffff)) / 512 - 64
        }
    }

    static func checkpoint(_ wait: @Sendable () async throws -> Void) async throws {
        try Task.checkCancellation()
        await Task.yield()
        try await wait()
        try Task.checkCancellation()
    }
}
