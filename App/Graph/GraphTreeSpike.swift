#if DEBUG
    /// Isolates the Barnes-Hut tree from renderer and layout iteration. Only the root's four
    /// quadrants build concurrently; the child reduction order never depends on scheduling.
    nonisolated struct GraphTreeSpike: Sendable {
        enum InputError: Error { case invalidPoint }

        private typealias Point = SIMD2<Double>
        private let points: [Point]
        private let root: Node?

        private struct Cell: Sendable {
            let center: Point
            let half: Double

            func quadrant(of point: Point) -> Int {
                (point.x < center.x ? 0 : 1) + (point.y < center.y ? 0 : 2)
            }

            func child(_ index: Int) -> Cell {
                let offset = half / 2
                return Cell(
                    center: center + Point(index & 1 == 0 ? -offset : offset, index & 2 == 0 ? -offset : offset),
                    half: offset)
            }
        }

        private struct Node: Sendable {
            let count: Int
            let mean: Point
            let indices: [Int]
            let children: [Branch]
        }

        private struct Branch: Sendable {
            let quadrant: Int
            let node: Node
        }

        private let cell: Cell

        static func build(
            _ points: [SIMD2<Double>], parallel: Bool = true,
            checkpoint: @escaping @Sendable () throws -> Void = {}
        ) async throws -> Self {
            try await pause(checkpoint)
            var half = 1.0
            for (index, point) in points.enumerated() {
                // A generous fixture bound keeps midpoint and force arithmetic finite.
                guard abs(point.x) <= 1e12, abs(point.y) <= 1e12 else { throw InputError.invalidPoint }
                half = max(half, abs(point.x), abs(point.y))
                if index % 256 == 255 { try await pause(checkpoint) }
            }
            let cell = Cell(center: .zero, half: half)
            let root = try await makeNode(
                Array(points.indices), in: cell, points: points, depth: 0, parallel: parallel, checkpoint: checkpoint)
            return Self(points: points, root: root, cell: cell)
        }

        func force(at index: Int, theta: Double) -> SIMD2<Double> {
            guard points.indices.contains(index), let root else { return .zero }
            return force(root, in: cell, index: index, theta: theta, containsTarget: true)
        }

        private func force(_ node: Node, in cell: Cell, index: Int, theta: Double, containsTarget: Bool) -> Point {
            let point = points[index]
            let delta = point - node.mean
            let distance = delta.x * delta.x + delta.y * delta.y
            if !containsTarget, 2 * cell.half < theta * distance.squareRoot() {
                return Self.repulsion(delta) * Double(node.count)
            }
            if node.children.isEmpty {
                return node.indices.reduce(into: .zero) { result, other in
                    if index != other { result += Self.repulsion(point - points[other]) }
                }
            }
            return node.children.reduce(into: .zero) { result, branch in
                result += force(
                    branch.node, in: cell.child(branch.quadrant), index: index, theta: theta,
                    containsTarget: containsTarget && cell.quadrant(of: point) == branch.quadrant)
            }
        }

        private static func repulsion(_ delta: Point) -> Point {
            delta / (delta.x * delta.x + delta.y * delta.y + 1)
        }

        private static func makeNode(
            _ indices: [Int], in cell: Cell, points: [Point], depth: Int, parallel: Bool,
            checkpoint: @escaping @Sendable () throws -> Void
        ) async throws -> Node? {
            guard let first = indices.first else { return nil }
            try Task.checkCancellation()
            var sum = Point.zero
            var coincident = true
            var buckets: [[Int]] = [[], [], [], []]
            for (offset, index) in indices.enumerated() {
                let point = points[index]
                coincident = coincident && point == points[first]
                sum += point
                buckets[cell.quadrant(of: point)].append(index)
                if offset % 256 == 255 { try await pause(checkpoint) }
            }
            let mean = sum / Double(indices.count)
            if indices.count <= 8 || coincident || depth == 24 {
                return Node(count: indices.count, mean: mean, indices: indices, children: [])
            }
            let children: [Branch]
            if parallel {
                children = try await withThrowingTaskGroup(of: Branch?.self) { group in
                    for (quadrant, bucket) in buckets.enumerated() where !bucket.isEmpty {
                        group.addTask {
                            try await makeNode(
                                bucket, in: cell.child(quadrant), points: points, depth: depth + 1, parallel: false,
                                checkpoint: checkpoint
                            ).map { Branch(quadrant: quadrant, node: $0) }
                        }
                    }
                    var built: [Branch] = []
                    for try await branch in group {
                        if let branch { built.append(branch) }
                    }
                    return built.sorted { $0.quadrant < $1.quadrant }
                }
            } else {
                var built: [Branch] = []
                for (quadrant, bucket) in buckets.enumerated() {
                    if let node = try await makeNode(
                        bucket, in: cell.child(quadrant), points: points, depth: depth + 1, parallel: false,
                        checkpoint: checkpoint)
                    {
                        built.append(Branch(quadrant: quadrant, node: node))
                    }
                }
                children = built
            }
            return Node(count: indices.count, mean: mean, indices: [], children: children)
        }

        private static func pause(_ checkpoint: @Sendable () throws -> Void) async throws {
            try Task.checkCancellation()
            try checkpoint()
            await Task.yield()
            try Task.checkCancellation()
        }
    }
#endif
