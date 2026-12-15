import CoreGraphics
import HaloUI
import Testing

@Suite struct SilhouettePathTests {
    private let metrics = NotchMetrics.thisMac

    private struct Element {
        var type: CGPathElementType
        var points: [CGPoint]
    }

    private static func elements(_ path: CGPath) -> [Element] {
        var result: [Element] = []
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            result.append(Element(type: element.type, points: (0..<count).map { element.points[$0] }))
        }
        return result
    }

    /// Every state of D2's table, plus degenerate inputs that exercise each clamp.
    private var cases: [(name: String, shape: NotchShape)] {
        let states: [(String, NotchShapeState)] = [
            ("aware", .aware(notice: false)), ("awareNotice", .aware(notice: true)),
            ("compactCapture", .compactCapture(hovered: false)),
            ("compactCaptureHovered", .compactCapture(hovered: true)),
            ("compactNotice", .compactNotice(hovered: false)), ("compactNoticeHovered", .compactNotice(hovered: true)),
            ("notice320", .notice(width: 320)), ("notice400", .notice(width: 400)), ("dial", .dial(withText: true)),
            ("shortDial", .shortDial), ("capturingDial", .capturingDial), ("hub3", .hub(rows: 3)),
        ]
        var result = states.map { ($0.0, NotchLayout.target($0.1, metrics: metrics)) }
        result += [
            ("r0", NotchShape(w: 160, d: 172, e: 5, r: 0)),
            ("rLargerThanW", NotchShape(w: 160, d: 172, e: 5, r: 500)),
            ("eLargerThanHalfD", NotchShape(w: 149.5, d: 32, e: 40, r: 10)),
            ("wBelowHalfN", NotchShape(w: 40, d: 172, e: 5, r: 12)),
            ("negative", NotchShape(w: -10, d: -10, e: -3, r: -3)),
        ]
        return result
    }

    @Test func nineElementsInFixedOrder() {
        let expected: [CGPathElementType] = [
            .moveToPoint, .addCurveToPoint, .addLineToPoint, .addCurveToPoint, .addLineToPoint, .addCurveToPoint,
            .addLineToPoint, .addCurveToPoint, .closeSubpath,
        ]
        for (name, s) in cases {
            let path = SilhouettePath.make(w: s.w, d: s.d, e: s.e, r: s.r, metrics: metrics)
            let types = Self.elements(path).map(\.type)
            #expect(types == expected, "\(name)")
        }
    }

    @Test func boundingBoxCentredOnAxis() {
        for (name, s) in cases {
            let box = SilhouettePath.make(w: s.w, d: s.d, e: s.e, r: s.r, metrics: metrics).boundingBoxOfPath
            #expect(abs(box.midX) <= 0.5, "\(name) midX \(box.midX)")
            #expect(box.minY == 0, "\(name) hangs from the screen edge")
        }
    }

    @Test func housingCornersInside() {
        // Corners inset by a quarter point: the housing's top corners lie on the screen edge itself.
        let housing = CGRect(x: -metrics.n / 2, y: 0, width: metrics.n, height: metrics.h).insetBy(dx: 0.25, dy: 0.25)
        let corners = [
            CGPoint(x: housing.minX, y: housing.minY), CGPoint(x: housing.maxX, y: housing.minY),
            CGPoint(x: housing.minX, y: housing.maxY), CGPoint(x: housing.maxX, y: housing.maxY),
        ]
        for (name, s) in cases {
            let path = SilhouettePath.make(w: s.w, d: s.d, e: s.e, r: s.r, metrics: metrics)
            for corner in corners {
                #expect(path.contains(corner), "\(name) misses housing corner \(corner)")
            }
        }
    }

    @Test func noSegmentRunsBackwards() {
        for (name, s) in cases {
            let points = Self.elements(SilhouettePath.make(w: s.w, d: s.d, e: s.e, r: s.r, metrics: metrics))
                .compactMap(\.points.last)
            #expect(points.count == 8, "\(name)")
            guard points.count == 8 else { continue }
            // Along each edge the end point never moves against that edge's direction.
            #expect(points[1].x >= points[0].x && points[1].y >= points[0].y, "\(name) left ear")
            #expect(points[2].y >= points[1].y && points[2].x == points[1].x, "\(name) left wall")
            #expect(points[3].x >= points[2].x && points[3].y >= points[2].y, "\(name) bottom-left corner")
            #expect(points[4].x >= points[3].x && points[4].y == points[3].y, "\(name) bottom edge")
            #expect(points[5].x >= points[4].x && points[5].y <= points[4].y, "\(name) bottom-right corner")
            #expect(points[6].y <= points[5].y && points[6].x == points[5].x, "\(name) right wall")
            #expect(points[7].x >= points[6].x && points[7].y <= points[6].y, "\(name) right ear")
            #expect(points[7].y == 0 && points[0].y == 0, "\(name) closes along the screen edge")
        }
    }

    @Test func clampsAndSnapping() {
        let s = SilhouettePath.clamped(w: 40, d: 10, e: 30, r: 99, metrics: metrics)
        #expect(s.w == 93.5)
        #expect(s.d == 32)
        #expect(s.e == 16)
        #expect(s.r == 16)
        let odd = SilhouettePath.clamped(w: 150.2, d: 40.1, e: 5, r: 10, metrics: metrics)
        #expect(odd.w == 150.5)
        #expect(odd.d == 40.5)
    }

    @Test func hitTestSubtractsCoveredBands() {
        let shape = NotchLayout.target(.compactCapture(hovered: false), metrics: metrics)
        let path = SilhouettePath.make(w: shape.w, d: shape.d, e: shape.e, r: shape.r, metrics: metrics)
        let bands = NotchLayout.coveredBands(.compactCapture(hovered: false), gapL: 0, gapR: 49, metrics: metrics)
        #expect(SilhouettePath.contains(CGPoint(x: 0, y: 16), in: path, excluding: bands))
        #expect(!SilhouettePath.contains(CGPoint(x: -120, y: 16), in: path, excluding: bands))
        #expect(SilhouettePath.contains(CGPoint(x: 130, y: 16), in: path, excluding: bands))
        #expect(!SilhouettePath.contains(CGPoint(x: 145, y: 16), in: path, excluding: bands))
        #expect(!SilhouettePath.contains(CGPoint(x: 0, y: 60), in: path, excluding: bands))
    }
}
