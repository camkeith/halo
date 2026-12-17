/// Barnes-Hut repulsion with an exact collision pass in nearby leaves.
struct GraphForceTree: Sendable {
    private typealias Point = SIMD2<Double>
    private let points: [Point]
    private let root: Cell?
    private static let collisionDistance = 12.0

    private struct Square: Sendable {
        let center: Point
        let half: Double

        func quadrant(_ point: Point) -> Int {
            (point.x < center.x ? 0 : 1) + (point.y < center.y ? 0 : 2)
        }

        func child(_ quadrant: Int) -> Square {
            let h = half / 2
            return Square(center: center + Point(quadrant & 1 == 0 ? -h : h, quadrant & 2 == 0 ? -h : h), half: h)
        }
    }

    private struct Cell: Sendable {
        let square: Square
        let count: Int
        let mean: Point
        let indices: [Int]
        let children: [Branch]
    }

    private struct Branch: Sendable {
        let quadrant: Int
        let cell: Cell
    }

    static func build(_ points: [SIMD2<Double>], wait: @escaping @Sendable () async throws -> Void) async throws -> Self
    {
        var half = 1.0
        for (index, point) in points.enumerated() {
            if index.isMultiple(of: 256) { try await GraphLayout.checkpoint(wait) }
            half = max(half, abs(point.x), abs(point.y))
        }
        let root = try await cell(
            Array(points.indices), points: points, square: .init(center: .zero, half: half), depth: 0, wait: wait)
        return Self(points: points, root: root)
    }

    private static func cell(
        _ indices: [Int], points: [Point], square: Square, depth: Int, wait: @escaping @Sendable () async throws -> Void
    ) async throws -> Cell? {
        guard let first = indices.first else { return nil }
        var sum = Point.zero
        var coincident = true
        var buckets = [[Int]](repeating: [], count: 4)
        for (offset, index) in indices.enumerated() {
            if offset.isMultiple(of: 256) { try await GraphLayout.checkpoint(wait) }
            let point = points[index]
            sum += point
            coincident = coincident && point == points[first]
            buckets[square.quadrant(point)].append(index)
        }
        let mean = sum / Double(indices.count)
        if indices.count <= 8 {
            return Cell(square: square, count: indices.count, mean: mean, indices: indices, children: [])
        }
        if coincident || depth == 24 {
            return Cell(square: square, count: indices.count, mean: mean, indices: [], children: [])
        }
        let children: [Branch]
        if depth == 0 {
            children = try await withThrowingTaskGroup(of: Branch?.self) { group in
                for (quadrant, bucket) in buckets.enumerated() where !bucket.isEmpty {
                    let child = square.child(quadrant)
                    group.addTask {
                        try await cell(bucket, points: points, square: child, depth: depth + 1, wait: wait)
                            .map { Branch(quadrant: quadrant, cell: $0) }
                    }
                }
                var branches: [Branch] = []
                for try await branch in group {
                    if let branch { branches.append(branch) }
                }
                return branches.sorted { $0.quadrant < $1.quadrant }
            }
        } else {
            var branches: [Branch] = []
            for (quadrant, bucket) in buckets.enumerated() where !bucket.isEmpty {
                let child = square.child(quadrant)
                if let branch = try await cell(bucket, points: points, square: child, depth: depth + 1, wait: wait) {
                    branches.append(Branch(quadrant: quadrant, cell: branch))
                }
            }
            children = branches
        }
        return Cell(square: square, count: indices.count, mean: mean, indices: [], children: children)
    }

    func force(at index: Int) throws -> SIMD2<Double> {
        guard let root else { return .zero }
        var visited = 0
        return try force(root, index: index, containsTarget: true, visited: &visited)
    }

    private func force(_ cell: Cell, index: Int, containsTarget: Bool, visited: inout Int) throws -> Point {
        visited += 1
        if visited.isMultiple(of: 256) { try Task.checkCancellation() }
        let point = points[index]
        let delta = point - cell.mean
        let distance = Self.length(delta)
        let offset = point - cell.square.center
        let nearCollision = max(abs(offset.x), abs(offset.y)) <= cell.square.half + Self.collisionDistance
        if !containsTarget, !nearCollision, 2 * cell.square.half < 0.9 * distance {
            return Self.repulsion(delta, distance: distance) * Double(cell.count)
        }
        if !cell.children.isEmpty {
            let quadrant = cell.square.quadrant(point)
            return try cell.children.reduce(into: Point.zero) { result, branch in
                result += try force(
                    branch.cell, index: index, containsTarget: containsTarget && branch.quadrant == quadrant,
                    visited: &visited)
            }
        }
        if cell.indices.isEmpty {
            let count = cell.count - (containsTarget ? 1 : 0)
            return Self.nearForce(delta, tie: index) * Double(count)
        }
        return cell.indices.reduce(into: Point.zero) { result, other in
            if index != other {
                result += Self.nearForce(point - points[other], tie: index < other ? 0 : 1)
            }
        }
    }

    private static func length(_ delta: Point) -> Double { (delta.x * delta.x + delta.y * delta.y).squareRoot() }

    private static func repulsion(_ delta: Point, distance: Double) -> Point {
        delta * (22 / (distance * distance + 1))
    }

    private static func nearForce(_ delta: Point, tie: Int) -> Point {
        let distance = length(delta)
        let direction = distance == 0 ? Point(tie.isMultiple(of: 2) ? -1 : 1, 0) : delta / distance
        return repulsion(delta, distance: distance) + direction * (max(0, collisionDistance - distance) * 0.3)
    }
}
