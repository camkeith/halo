import CoreGraphics
import Foundation
import SwiftUI

// Ear curve idea follows DynamicNotchKit NotchShape (MIT):
// https://github.com/MrKai77/DynamicNotchKit
// Re-implemented here as one fixed-element-count CGPath so Core Animation can
// interpolate any two islands (add-notch-island design.md 4.2).

/// One island silhouette and its content mask (add-notch-island design.md 4.2).
public struct IslandPath {
    /// Closed hull path, top-left origin, y down, centred on x = 0. Ears may extend past `bounds`.
    public var path: CGPath
    /// Island minus the housing rect (even-odd). Nothing under the housing is drawn.
    public var contentMask: CGPath
    /// Logical size from the size table (ears excluded from width).
    public var bounds: CGRect
    /// Path element count; identical for every island so `CAShapeLayer` can interpolate.
    public var elementCount: Int

    /// Builds one island from wing / body sizes and notch geometry (design.md 4.2).
    public static func make(
        wL: CGFloat, wR: CGFloat, peek: CGFloat, bodyWidth: CGFloat, bodyHeight: CGFloat,
        geometry: NotchGeometry
    ) -> IslandPath {
        make(
            wL: wL, wR: wR, peek: peek, bodyWidth: bodyWidth, bodyHeight: bodyHeight, n: geometry.n,
            h: geometry.h, m: geometry.m)
    }

    /// Same generator with explicit N, H, M (for tests and the SwiftUI twin).
    public static func make(
        wL: CGFloat, wR: CGFloat, peek: CGFloat, bodyWidth: CGFloat, bodyHeight: CGFloat,
        n: CGFloat, h: CGFloat, m: CGFloat
    ) -> IslandPath {
        let e = HaloTokens.Island.ear
        let wingR = HaloTokens.Island.wingRadius
        let shoulder = HaloTokens.Island.shoulder
        let topR = HaloTokens.Island.bodyRadiusRest
        let botR = HaloTokens.Island.bodyRadiusOpen
        let overdraw = HaloTokens.Island.overdraw

        let wingL = max(0, wL)
        let wingRight = max(0, wR)
        let peekDrop = max(0, peek)
        let bodyW = max(0, bodyWidth)
        let bodyH = max(0, bodyHeight)
        let hasBody = bodyH > 0.5 && bodyW > 0.5

        let neckHalf = n / 2 + overdraw
        let leftWall = -(neckHalf + wingL)
        let neckWidth = n + 2 * overdraw + wingL + wingRight

        // Body junction at M + shoulder (y_b = 40 on this Mac). Without a body, bottom is H + peek.
        let bodyTopY = hasBody ? m + shoulder : h + peekDrop
        let neckY = hasBody ? min(h + peekDrop, bodyTopY) : h + peekDrop
        let bodyBottomY = hasBody ? bodyTopY + bodyH : neckY
        let bodyLeft = hasBody ? -bodyW / 2 : leftWall

        // Build the left half as an ordered point list, then mirror. Every call emits the same
        // op kinds so Core Animation can interpolate (zero-length when a part is absent).
        let hull = CGMutablePath()
        let left = leftSide(
            wallX: leftWall, ear: e, wingRadius: wingR, neckY: neckY, hasBody: hasBody,
            bodyLeft: bodyLeft, bodyTopY: bodyTopY, bodyBottomY: bodyBottomY, topR: topR,
            botR: botR, neckWidth: neckWidth, bodyW: bodyW)
        guard let first = left.first else {
            return IslandPath(
                path: hull, contentMask: hull, bounds: .zero, elementCount: 0)
        }
        hull.move(to: first.point)
        for step in left.dropFirst() {
            emit(step, into: hull)
        }

        // Bottom edge to the mirrored last left point, then climb the right side (mirrored, reversed).
        // Drop the mirrored `.move` tip so we do not open a new subpath; close along the screen edge.
        let right = left.dropFirst().map { step -> PathStep in
            PathStep(
                op: step.op == .move ? .line : step.op,
                point: CGPoint(x: -step.point.x, y: step.point.y),
                control: step.control.map { CGPoint(x: -$0.x, y: $0.y) })
        }.reversed()
        if let firstRight = right.first {
            hull.addLine(to: firstRight.point)
            for step in right.dropFirst() {
                emit(step, into: hull)
            }
        }
        // Right ear tip (mirror of start) then close along y = 0.
        hull.addLine(to: CGPoint(x: -first.point.x, y: first.point.y))
        hull.closeSubpath()

        let logicalWidth = max(neckWidth, hasBody ? bodyW : 0)
        let logicalHeight = hasBody ? bodyBottomY : neckY
        let logical = CGRect(
            x: -logicalWidth / 2, y: 0, width: logicalWidth, height: logicalHeight)

        let mask = CGMutablePath()
        mask.addPath(hull)
        mask.addRect(CGRect(x: -n / 2, y: 0, width: n, height: h))

        return IslandPath(
            path: hull, contentMask: mask, bounds: logical, elementCount: countElements(hull))
    }

    // MARK: - Fixed left-side sequence

    /// Ordered steps from the left ear tip down to the bottom-centre approach.
    /// Ops: ear quad, wall line, wing corner quad, neck bottom line, shoulder quad,
    /// body top line, body top corner quad, body wall line, body bottom corner quad.
    private static func leftSide(
        wallX: CGFloat, ear: CGFloat, wingRadius: CGFloat, neckY: CGFloat, hasBody: Bool,
        bodyLeft: CGFloat, bodyTopY: CGFloat, bodyBottomY: CGFloat, topR: CGFloat, botR: CGFloat,
        neckWidth: CGFloat, bodyW: CGFloat
    ) -> [PathStep] {
        let tip = CGPoint(x: wallX - ear, y: 0)
        let afterEar = CGPoint(x: wallX, y: ear)
        let depth = max(0, neckY - ear)
        let rWing = min(wingRadius, depth, max(0, abs(wallX)))
        let beforeCorner = CGPoint(x: wallX, y: max(ear, neckY - rWing))
        let afterCorner = CGPoint(x: wallX + rWing, y: neckY)

        var steps: [PathStep] = [
            PathStep(op: .move, point: tip, control: nil),
            // 1. Ear
            PathStep(op: .quad, point: afterEar, control: CGPoint(x: wallX, y: 0)),
            // 2. Neck wall
            PathStep(op: .line, point: beforeCorner, control: nil),
            // 3. Wing bottom corner
            PathStep(op: .quad, point: afterCorner, control: CGPoint(x: wallX, y: neckY)),
        ]

        if hasBody {
            let flares = bodyW > neckWidth + 0.5
            let straight = abs(bodyW - neckWidth) <= 0.5
            // 4. Neck bottom edge to the shoulder start (back at the wall foot when flaring).
            let shoulderStart = CGPoint(x: wallX, y: neckY)
            steps.append(PathStep(op: .line, point: shoulderStart, control: nil))

            if straight {
                // Zero-length shoulder, top edge, top corner; wall drops from the neck.
                let drop = CGPoint(x: wallX, y: bodyTopY)
                steps.append(PathStep(op: .quad, point: drop, control: drop))  // 5 shoulder
                steps.append(PathStep(op: .line, point: drop, control: nil))  // 6 top edge
                steps.append(PathStep(op: .quad, point: drop, control: drop))  // 7 top corner
                let wallFoot = CGPoint(x: wallX, y: max(bodyTopY, bodyBottomY - botR))
                steps.append(PathStep(op: .line, point: wallFoot, control: nil))  // 8 wall
                steps.append(
                    PathStep(
                        op: .quad, point: CGPoint(x: wallX + botR, y: bodyBottomY),
                        control: CGPoint(x: wallX, y: bodyBottomY)))  // 9 bottom corner
            } else if flares {
                // 5. Shoulder fillet out to the body top-left.
                let shoulderEnd = CGPoint(x: bodyLeft, y: bodyTopY)
                steps.append(
                    PathStep(
                        op: .quad, point: shoulderEnd,
                        control: CGPoint(x: wallX, y: bodyTopY)))
                // 6. Body top edge to the top corner start.
                let topCornerStart = CGPoint(x: bodyLeft + topR, y: bodyTopY)
                steps.append(PathStep(op: .line, point: topCornerStart, control: nil))
                // 7. Body top corner.
                steps.append(
                    PathStep(
                        op: .quad, point: CGPoint(x: bodyLeft, y: bodyTopY + topR),
                        control: CGPoint(x: bodyLeft, y: bodyTopY)))
                // 8. Body wall.
                let wallFoot = CGPoint(x: bodyLeft, y: max(bodyTopY + topR, bodyBottomY - botR))
                steps.append(PathStep(op: .line, point: wallFoot, control: nil))
                // 9. Body bottom corner.
                steps.append(
                    PathStep(
                        op: .quad, point: CGPoint(x: bodyLeft + botR, y: bodyBottomY),
                        control: CGPoint(x: bodyLeft, y: bodyBottomY)))
            } else {
                // Body narrower: step in.
                steps.append(
                    PathStep(
                        op: .quad, point: CGPoint(x: bodyLeft, y: bodyTopY),
                        control: CGPoint(x: bodyLeft, y: neckY)))
                steps.append(
                    PathStep(op: .line, point: CGPoint(x: bodyLeft + topR, y: bodyTopY), control: nil)
                )
                steps.append(
                    PathStep(
                        op: .quad, point: CGPoint(x: bodyLeft, y: bodyTopY + topR),
                        control: CGPoint(x: bodyLeft, y: bodyTopY)))
                let wallFoot = CGPoint(x: bodyLeft, y: max(bodyTopY + topR, bodyBottomY - botR))
                steps.append(PathStep(op: .line, point: wallFoot, control: nil))
                steps.append(
                    PathStep(
                        op: .quad, point: CGPoint(x: bodyLeft + botR, y: bodyBottomY),
                        control: CGPoint(x: bodyLeft, y: bodyBottomY)))
            }
        } else {
            // No body: keep the same op count with zero-length body parts on the neck bottom.
            let inner = CGPoint(x: min(afterCorner.x, wallX + max(rWing, 0)), y: neckY)
            steps.append(PathStep(op: .line, point: inner, control: nil))  // 4
            steps.append(PathStep(op: .quad, point: inner, control: inner))  // 5
            steps.append(PathStep(op: .line, point: inner, control: nil))  // 6
            steps.append(PathStep(op: .quad, point: inner, control: inner))  // 7
            steps.append(PathStep(op: .line, point: inner, control: nil))  // 8
            steps.append(PathStep(op: .quad, point: inner, control: inner))  // 9
        }
        return steps
    }

    private static func emit(_ step: PathStep, into path: CGMutablePath) {
        switch step.op {
        case .move:
            path.move(to: step.point)
        case .line:
            path.addLine(to: step.point)
        case .quad:
            path.addQuadCurve(to: step.point, control: step.control ?? step.point)
        }
    }

    private static func countElements(_ path: CGPath) -> Int {
        var count = 0
        path.applyWithBlock { _ in count += 1 }
        return count
    }

    private enum Op { case move, line, quad }

    private struct PathStep {
        var op: Op
        var point: CGPoint
        var control: CGPoint?
    }
}

/// SwiftUI twin of `IslandPath` for previews and snapshot tests (design.md 4.2).
public struct IslandShape: Shape {
    public var wL: CGFloat
    public var wR: CGFloat
    public var peek: CGFloat
    public var bodyWidth: CGFloat
    public var bodyHeight: CGFloat
    public var n: CGFloat
    public var h: CGFloat
    public var m: CGFloat

    public init(
        wL: CGFloat, wR: CGFloat, peek: CGFloat = 0, bodyWidth: CGFloat = 0,
        bodyHeight: CGFloat = 0, n: CGFloat, h: CGFloat, m: CGFloat
    ) {
        self.wL = wL
        self.wR = wR
        self.peek = peek
        self.bodyWidth = bodyWidth
        self.bodyHeight = bodyHeight
        self.n = n
        self.h = h
        self.m = m
    }

    public func path(in rect: CGRect) -> Path {
        let island = IslandPath.make(
            wL: wL, wR: wR, peek: peek, bodyWidth: bodyWidth, bodyHeight: bodyHeight, n: n, h: h,
            m: m)
        let box = island.path.boundingBoxOfPath
        guard box.width > 0.5, box.height > 0.5 else { return Path() }
        let scale = min(rect.width / box.width, rect.height / box.height)
        var transform = CGAffineTransform.identity
            .translatedBy(x: rect.midX, y: rect.minY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -box.midX, y: -box.minY)
        return Path(island.path.copy(using: &transform) ?? island.path)
    }
}
