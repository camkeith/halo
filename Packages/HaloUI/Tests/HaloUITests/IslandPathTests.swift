import CoreGraphics
import HaloUI
import Testing

@Suite struct IslandPathTests {
    private let n: CGFloat = 185
    private let h: CGFloat = 32
    private let m: CGFloat = 34

    /// Spec 4.3 size table rows (this Mac). `rest` is omitted (nothing drawn).
    private var table:
        [(
            name: String, wL: CGFloat, wR: CGFloat, peek: CGFloat, bodyW: CGFloat, bodyH: CGFloat, width: CGFloat,
            height: CGFloat
        )]
    {
        [
            ("peek", 4, 4, 2, 0, 0, 195, 34), ("listening", 56, 56, 0, 0, 0, 299, 32),
            ("alwaysOn", 40, 0, 0, 0, 0, 227, 32), ("meeting", 72, 72, 0, 0, 0, 331, 32),
            ("meetingSettled", 24, 0, 0, 0, 0, 211, 32), ("dialRest", 0, 0, 0, 299, 152, 299, 192),
            ("dialCapturing", 56, 56, 0, 299, 124, 299, 164), ("dialMeeting", 72, 72, 0, 331, 124, 331, 164),
            ("dialSettled", 24, 0, 0, 299, 124, 299, 164), ("noticeRest", 0, 0, 0, 320, 56, 320, 96),
            ("drop", 0, 0, 0, 299, 76, 299, 116),
        ]
    }

    @Test func equalElementCountsAcrossTable() {
        let counts = table.map {
            IslandPath.make(
                wL: $0.wL, wR: $0.wR, peek: $0.peek, bodyWidth: $0.bodyW, bodyHeight: $0.bodyH, n: n, h: h, m: m
            ).elementCount
        }
        let first = counts[0]
        #expect(first > 0)
        for (row, count) in zip(table, counts) {
            #expect(count == first, "\(row.name) has \(count) elements, expected \(first)")
        }
    }

    @Test func boundsMatchSizeTableWithinHalfPoint() {
        for row in table {
            let island = IslandPath.make(
                wL: row.wL, wR: row.wR, peek: row.peek, bodyWidth: row.bodyW, bodyHeight: row.bodyH, n: n, h: h, m: m)
            #expect(
                abs(island.bounds.width - row.width) <= 0.5, "\(row.name) width \(island.bounds.width) ≠ \(row.width)")
            #expect(
                abs(island.bounds.height - row.height) <= 0.5,
                "\(row.name) height \(island.bounds.height) ≠ \(row.height)")
        }
    }

    @Test func contentMaskHasNoPixelInsideHousing() {
        let island = IslandPath.make(wL: 56, wR: 56, peek: 0, bodyWidth: 0, bodyHeight: 0, n: n, h: h, m: m)
        let housing = CGRect(x: -n / 2, y: 0, width: n, height: h)
        // Sample a grid inside the housing; even-odd fill of the mask must be false there.
        let inset = housing.insetBy(dx: 4, dy: 4)
        var x = inset.minX + 2
        while x < inset.maxX {
            var y = inset.minY + 2
            while y < inset.maxY {
                #expect(
                    !island.contentMask.contains(CGPoint(x: x, y: y), using: .evenOdd),
                    "mask covers housing at (\(x), \(y))")
                y += 6
            }
            x += 12
        }
    }

    @Test func symmetricWingsAreMirrorSymmetric() {
        let island = IslandPath.make(wL: 56, wR: 56, peek: 0, bodyWidth: 0, bodyHeight: 0, n: n, h: h, m: m)
        // Bounding box must be centred on x = 0 within 0.5 pt.
        let box = island.path.boundingBoxOfPath
        #expect(abs(box.midX) <= 0.5)
        // Sample left-edge and right-edge x extremes: |minX| ≈ maxX.
        #expect(abs(abs(box.minX) - box.maxX) <= 0.5)
    }

    @Test func listeningTopEdgeIncludesEars() {
        let island = IslandPath.make(wL: 56, wR: 56, peek: 0, bodyWidth: 0, bodyHeight: 0, n: n, h: h, m: m)
        let box = island.path.boundingBoxOfPath
        // 299 logical + 2×5 ear = 309 at the top edge.
        #expect(abs(box.width - 309) <= 0.5)
        #expect(abs(island.bounds.width - 299) <= 0.5)
    }

    @Test func shapeTwinProducesNonEmptyPath() {
        let shape = IslandShape(wL: 56, wR: 56, n: n, h: h, m: m)
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 300, height: 40))
        #expect(!path.boundingRect.isEmpty)
    }
}
