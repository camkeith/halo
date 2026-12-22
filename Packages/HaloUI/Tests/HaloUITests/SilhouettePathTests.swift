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
            ("meeting", .meeting), ("meetingSettled", .meetingSettled),
            ("meetingCapture", .meetingCapture(hovered: false)),
            ("meetingCaptureHovered", .meetingCapture(hovered: true)),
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

/// add-notch-membrane M7, M18: the membrane form of the path.
extension SilhouettePathTests {
    private var membraneCases: [(name: String, shape: NotchShape)] {
        let points: [CGPoint] = [
            CGPoint(x: 0, y: metrics.h + 36), CGPoint(x: -40, y: 50), CGPoint(x: 128.5, y: 15),
            CGPoint(x: 30, y: metrics.h + 6), CGPoint(x: -200, y: 40), CGPoint(x: 0, y: 0),
        ]
        return points.map { ("pointer \($0)", NotchMembrane.target(pointer: $0, metrics: metrics)) }
    }

    @Test func membraneFormHasFortyEightElements() {
        for (name, shape) in membraneCases {
            let elements = Self.elements(SilhouettePath.makeMembrane(shape: shape, metrics: metrics))
            #expect(elements.count == 48, "\(name)")
            #expect(elements.first?.type == .moveToPoint)
            #expect(elements.last?.type == .closeSubpath)
            let lines = elements.filter { $0.type == .addLineToPoint }.count
            #expect(lines == NotchMembrane.edgeSegments + 2, "\(name): 40 edge segments plus two walls")
        }
        #expect(SilhouettePath.make(membraneCases[0].shape, metrics: metrics).boundingBoxOfPath.maxY > metrics.h)
    }

    /// With no swell and no tilt the membrane form draws exactly the nine-element outline.
    @Test func membraneFormWithoutSwellOrTiltEqualsTheNineElementOutline() {
        let shapes = [
            NotchMembrane.zeroShape(metrics: metrics), NotchLayout.target(.aware(notice: false), metrics: metrics),
            NotchShape(w: 100, d: 40, e: 5, r: 10),
        ]
        for shape in shapes {
            let nine = SilhouettePath.make(w: shape.w, d: shape.d, e: shape.e, r: shape.r, metrics: metrics)
            let membrane = SilhouettePath.makeMembrane(shape: shape, metrics: metrics)
            #expect(nine.boundingBoxOfPath == membrane.boundingBoxOfPath)
            for x in stride(from: -120.0, through: 120.0, by: 1.5) {
                for y in stride(from: 0.25, through: 45.0, by: 1.5) {
                    let p = CGPoint(x: x, y: y)
                    #expect(nine.contains(p) == membrane.contains(p), "\(shape) at \(p)")
                }
            }
        }
    }

    @Test func membraneFormKeepsTheHousingInsideAndNeverRisesAboveTheScreenEdge() {
        // At d = H the bottom corners round the housing's own rounded corners, so those are checked inset by r.
        let housing = CGRect(x: -metrics.n / 2, y: 0, width: metrics.n, height: metrics.h).insetBy(dx: 0.25, dy: 0.25)
        for (name, shape) in membraneCases {
            let path = SilhouettePath.makeMembrane(shape: shape, metrics: metrics)
            let r = SilhouettePath.clampedMembrane(shape, metrics: metrics).r
            for corner in [
                CGPoint(x: housing.minX, y: housing.minY), CGPoint(x: housing.maxX, y: housing.minY),
                CGPoint(x: housing.minX, y: housing.maxY - r), CGPoint(x: housing.maxX, y: housing.maxY - r),
                CGPoint(x: housing.minX + r, y: housing.maxY), CGPoint(x: housing.maxX - r, y: housing.maxY),
            ] {
                #expect(path.contains(corner), "\(name) misses \(corner)")
            }
            let points = Self.elements(path).flatMap(\.points)
            #expect(points.allSatisfy { $0.y >= 0 }, "\(name)")
            #expect(path.boundingBoxOfPath.minY == 0)
        }
    }

    @Test func membraneLowerEdgeRunsForwardAndBelowTheDepth() {
        for (name, shape) in membraneCases {
            let s = SilhouettePath.clampedMembrane(shape, metrics: metrics)
            let elements = Self.elements(SilhouettePath.makeMembrane(shape: shape, metrics: metrics))
            // Elements 4 to 43 are the lower edge.
            let edge = elements[4...43].compactMap(\.points.last)
            #expect(edge.count == 40)
            var lastX = -CGFloat.infinity
            var deepest = CGPoint(x: 0, y: -1)
            for point in edge {
                #expect(point.x > lastX, "\(name): the edge runs backwards at \(point)")
                #expect(point.y >= s.d - 1e-9, "\(name): above d at \(point)")
                lastX = point.x
                if point.y > deepest.y { deepest = point }
            }
            if shape.swell > 0.5 {
                // The deepest point sits under the swell centre, within one segment.
                let segment = (s.right - s.r - (-s.left + s.r)) / 40
                #expect(abs(deepest.x - shape.swellX) <= segment + 1e-6, "\(name): deepest \(deepest.x)")
            }
        }
    }

    /// notch-shape "One silhouette family": centred only with no tilt; otherwise offset by the tilt.
    @Test func membraneBoundingBoxIsCentredOnlyWithoutTilt() {
        for (name, shape) in membraneCases {
            let box = SilhouettePath.makeMembrane(shape: shape, metrics: metrics).boundingBoxOfPath
            #expect(abs(box.midX - shape.tilt) <= 1 / metrics.scale + 1e-9, "\(name) midX \(box.midX)")
            var level = shape
            level.tilt = 0
            let centred = SilhouettePath.makeMembrane(shape: level, metrics: metrics).boundingBoxOfPath
            #expect(abs(centred.midX) <= 0.5, "\(name) without tilt")
        }
    }

    @Test func makeChoosesTheFamilyFromTheShape() {
        let swell = NotchMembrane.target(pointer: CGPoint(x: 0, y: metrics.h + 20), metrics: metrics)
        #expect(Self.elements(SilhouettePath.make(swell, metrics: metrics)).count == 48)
        let aware = NotchLayout.target(.aware(notice: false), metrics: metrics)
        #expect(Self.elements(SilhouettePath.make(aware, metrics: metrics)).count == 9)
        #expect(Self.elements(SilhouettePath.make(aware, membrane: true, metrics: metrics)).count == 48)
    }
}
