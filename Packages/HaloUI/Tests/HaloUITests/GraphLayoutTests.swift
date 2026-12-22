import Foundation
import Testing

@testable import HaloUI

struct GraphLayoutTests {
    @Test func progressPreservesWarmStartPinsAndSettledResult() async throws {
        actor Frames {
            var values: [[String: SIMD2<Double>]] = []
            func append(_ points: [String: SIMD2<Double>]) { values.append(points) }
        }
        let nodes = [GraphLayout.Node(id: "b"), .init(id: "a", webPin: SIMD2(12, 37)), .init(id: "c")]
        let links = [GraphLayout.Link("a", "b")]
        let warm = ["a": SIMD2<Double>(1, 2), "b": SIMD2(100, 100)]
        let baseline = try await GraphLayout.solve(nodes: nodes, links: links, mode: .web, warm: warm)
        let first = Frames()
        let second = Frames()
        let settled = try await GraphLayout.solve(
            nodes: nodes, links: links, mode: .web, warm: warm, onProgress: { await first.append($0) })
        _ = try await GraphLayout.solve(
            nodes: nodes.reversed(), links: links, mode: .web, warm: warm, onProgress: { await second.append($0) })
        let frames = await first.values
        #expect(await second.values == frames)
        try #require(frames.count == 2)
        #expect(frames[0]["b"] == warm["b"])
        #expect(frames[1]["b"] != frames[0]["b"])
        #expect(frames.allSatisfy { $0["a"] == SIMD2(12, 37) && $0.count == nodes.count })
        #expect(settled == baseline)
    }

    @Test func cancellationDuringSeedStopsBeforeImprovement() async {
        let task = Task {
            try await GraphLayout.solve(
                nodes: [.init(id: "a"), .init(id: "b")], links: [], mode: .web,
                onProgress: { _ in
                    #expect(!Task.isCancelled)
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func admissionCanInterruptAnOngoingSolve() async {
        actor Admission {
            var checks = 0

            func wait() throws {
                checks += 1
                if checks == 12 { throw CancellationError() }
            }
        }
        let admission = Admission()
        await #expect(throws: CancellationError.self) {
            _ = try await GraphLayout.solve(
                nodes: [.init(id: "a"), .init(id: "b")], links: [], mode: .web,
                wait: { try await admission.wait() })
        }
        #expect(await admission.checks == 12)
    }

    @Test func emptyAndSparseInputsStayFiniteAndDeterministic() async throws {
        let sparse = [GraphLayout.Node(id: "b"), .init(id: "a"), .init(id: "c")]
        let edge = GraphLayout.Link("a", "b")
        let empty = try await GraphLayout.solve(nodes: [], links: [edge], mode: .web)
        let first = try await GraphLayout.solve(nodes: sparse, links: [edge], mode: .web, seed: 55)
        let second = try await GraphLayout.solve(
            nodes: sparse.reversed(), links: [edge, .init("gone", "a")], mode: .web, seed: 55)
        #expect(empty.isEmpty)
        #expect(first == second)
        #expect(first.count == 3)
        #expect(first.values.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(first["a"] != first["b"])
    }

    @Test func latestEligibleActivityAtOrBeforeEndUsesViewingZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let end = try #require(ISO8601DateFormatter().date(from: "2026-03-01T00:00:00Z"))
        let future = end.addingTimeInterval(12 * 3600)
        let earlier = end.addingTimeInterval(-48 * 3600)
        let january = end.addingTimeInterval(-32 * 86400)
        let bands = GraphLayout.bands(
            nodes: [
                .init(id: "feb", activity: [future, january, end]),
                .init(id: "same", activity: [earlier]),
                .init(id: "jan", activity: [january]),
                .init(id: "undated", activity: [future]),
                .init(id: "empty"),
            ], end: end, calendar: calendar)
        let monthStart = try #require(calendar.date(from: DateComponents(year: 2026, month: 2, day: 1)))
        #expect(bands["feb"] == .month(monthStart))
        #expect(bands["same"] == bands["feb"])
        #expect(bands["jan"] != bands["feb"])
        #expect(bands["undated"] == .undated)
        #expect(bands["empty"] == .undated)
        #expect(GraphLayout.rows(for: bands) == ["jan": 0, "feb": 1, "same": 1, "undated": 2, "empty": 2])
    }

    @Test func pinsAreIndependentAndStrataUsesOnlyX() async throws {
        let node = GraphLayout.Node(id: "a", webPin: SIMD2(12, 37), strataPinX: -9)
        let web = try await GraphLayout.solve(nodes: [node], links: [], mode: .web)
        let strata = try await GraphLayout.solve(nodes: [node], links: [], mode: .strata(rows: ["a": 2]))
        #expect(web["a"] == SIMD2(12, 37))
        #expect(strata["a"] == SIMD2(-9, 2 * GraphLayout.bandSpacing))
    }

    @Test func previewNeverPlansASolveAndCommitWarmsOnlyChangedBandsAndNeighbors() {
        let january = GraphLayout.Band.month(Date(timeIntervalSince1970: 0))
        let february = GraphLayout.Band.month(Date(timeIntervalSince1970: 2_678_400))
        let march = GraphLayout.Band.month(Date(timeIntervalSince1970: 5_097_600))
        let previous = ["a": january, "b": january, "c": february, "d": february, "far": .undated]
        var next = previous
        next["a"] = march
        let links = [GraphLayout.Link("a", "b"), .init("b", "c"), .init("c", "far")]
        #expect(GraphLayout.settlePlan(from: previous, to: next, links: links, phase: .preview) == nil)
        #expect(GraphLayout.settlePlan(from: previous, to: previous, links: links, phase: .commit) == nil)
        let plan = GraphLayout.settlePlan(from: previous, to: next, links: links, phase: .commit)
        #expect(plan?.activeIDs == ["a", "b"])
        #expect(plan?.tickLimit == 60)
        let linked = GraphLayout.settlePlan(from: previous, to: next, links: links + [.init("a", "c")], phase: .commit)
        #expect(linked?.activeIDs == ["a", "b", "c"])
    }

    @Test func warmSolveKeepsUnchangedXAndUsesCommittedY() async throws {
        let nodes = [GraphLayout.Node(id: "a"), .init(id: "b"), .init(id: "c")]
        let warm = ["a": SIMD2<Double>(0, 0), "b": SIMD2(0, 0), "c": SIMD2(100, 0)]
        let layout = try await GraphLayout.solve(
            nodes: nodes, links: [], mode: .strata(rows: ["a": 1, "b": 1, "c": 2]),
            warm: warm, plan: .init(activeIDs: ["a", "b"], tickLimit: 60))
        #expect(layout["c"] == SIMD2(100, 2 * GraphLayout.bandSpacing))
        #expect(layout["a"]?.y == GraphLayout.bandSpacing)
        #expect(layout["b"]?.y == GraphLayout.bandSpacing)
        #expect(layout["a"]?.x != layout["b"]?.x)
    }

    @Test func missingStrataRowUsesUndatedWithoutOverflow() async throws {
        let nodes = [GraphLayout.Node(id: "a"), .init(id: "b")]
        let layout = try await GraphLayout.solve(nodes: nodes, links: [], mode: .strata(rows: ["a": Int.max]))
        #expect(layout["b"]?.y.isFinite == true)
    }

    @Test func parallelQuadrantReductionsAreStableAcrossInputOrder() async throws {
        let nodes = (0..<32).map { GraphLayout.Node(id: "n\($0)") }
        let links = zip(nodes, nodes.dropFirst()).map { GraphLayout.Link($0.id, $1.id) }
        let first = try await GraphLayout.solve(nodes: nodes, links: links, mode: .web, seed: 71)
        let reversed = try await GraphLayout.solve(
            nodes: nodes.reversed(), links: links.reversed(), mode: .web, seed: 71)
        #expect(first == reversed)
        #expect(first.count == nodes.count)
        #expect(first.values.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    @Test func cancelledSolveDoesNotReturnPartialPositions() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await GraphLayout.solve(nodes: [.init(id: "a")], links: [], mode: .web)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

extension GraphLayoutTests {
    /// add-graph-view O2: a dense band draws 40 items and reports the rest as a count, per band.
    @Test func aDenseBandDrawsFortyAndCountsTheRest() {
        let month = GraphLayout.Band.month(Date(timeIntervalSince1970: 1_800_000_000))
        let dense = (0..<55).map { "dense-\(String(format: "%03d", $0))" }
        let sparse = (0..<3).map { "sparse-\($0)" }
        var bands: [String: GraphLayout.Band] = [:]
        for id in dense { bands[id] = month }
        for id in sparse { bands[id] = .undated }
        let contents = GraphLayout.bandContents(order: dense + sparse, bands: bands)

        #expect(contents.shown.count == GraphLayout.bandLimit + sparse.count)
        #expect(contents.more == [month: 15])
        #expect(contents.hiddenCount == 15)
        // The first forty in the caller's order are the drawn ones, and the order is honoured exactly.
        #expect(contents.shown.isSuperset(of: dense.prefix(GraphLayout.bandLimit)))
        #expect(contents.shown.isDisjoint(with: dense.dropFirst(GraphLayout.bandLimit)))
        #expect(contents.shown.isSuperset(of: sparse))
        // Reversing the order moves the cap, so the selection is not a set coincidence.
        let reversed = GraphLayout.bandContents(order: (dense + sparse).reversed(), bands: bands)
        #expect(reversed.more == [month: 15])
        #expect(reversed.shown.isSuperset(of: dense.suffix(GraphLayout.bandLimit)))
        // A band exactly at the limit reports nothing.
        let exact = GraphLayout.bandContents(order: Array(dense.prefix(40)), bands: bands)
        #expect(exact.more.isEmpty)
        #expect(exact.hiddenCount == 0)
        // An id with no band is not drawn and not counted.
        let stray = GraphLayout.bandContents(order: ["stray"], bands: bands)
        #expect(stray.shown.isEmpty)
        #expect(stray.more.isEmpty)
    }
    /// An item past the cap stands one step after its own row's last drawn item, on that row's line.
    @Test func anItemPastTheCapStandsAtTheEndOfItsRow() {
        let june = GraphLayout.Band.month(Date(timeIntervalSince1970: 1_780_000_000))
        let july = GraphLayout.Band.month(Date(timeIntervalSince1970: 1_783_000_000))
        let drawn: [String: GraphLayout.Band] = ["a": june, "b": june, "c": july]
        let points: [String: SIMD2<Double>] = ["a": SIMD2(90, 0), "b": SIMD2(-20, 0), "c": SIMD2(-300, 48)]
        let placed = GraphLayout.overflowPoints(
            ["late": june, "later": june, "other": july, "stray": .undated], drawn: drawn, points: points)
        #expect(
            placed == [
                "late": SIMD2(90 + GraphLayout.restingDistance, 0),
                "later": SIMD2(90 + GraphLayout.restingDistance, 0),
                "other": SIMD2(-300 + GraphLayout.restingDistance, 48),
            ])
        #expect(GraphLayout.overflowPoints([:], drawn: drawn, points: points).isEmpty)
    }
}
