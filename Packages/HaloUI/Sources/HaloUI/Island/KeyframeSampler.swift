import CoreGraphics
import Foundation
import QuartzCore

/// Samples an analytic spring into keyframe times and values (design.md 13.1 T3, T5).
public enum KeyframeSampler {
    /// Shared sample clock: 0…settling (99.5 %) at `framesPerSecond`.
    public static func sampleTimes(
        spring: IslandSpring, framesPerSecond: Double, from: Double = 0, to: Double = 1
    ) -> [Double] {
        let fps = max(framesPerSecond, 1)
        let end = IslandMovement.settlingTime(
            spring: spring, remainingFraction: 0.005, from: from, to: to)
        let dt = 1.0 / fps
        var times: [Double] = [0]
        var t = dt
        while t < end - 1e-12 {
            times.append(t)
            t += dt
        }
        if times.last != end {
            times.append(end)
        }
        return times
    }

    /// Scalar samples of one spring axis at the shared times.
    public static func sampleScalars(
        spring: IslandSpring, from: Double, to: Double, initialVelocity: Double = 0,
        times: [Double]
    ) -> [Double] {
        times.map {
            IslandMovement.solve(
                spring: spring, from: from, to: to, initialVelocity: initialVelocity, time: $0
            ).value
        }
    }

    /// Hull path samples: wing width progresses from `wFrom` to `wTo` (symmetric) under `spring`.
    public static func sampleHullPaths(
        geometry: NotchGeometry, wFrom: CGFloat, wTo: CGFloat, spring: IslandSpring,
        framesPerSecond: Double, peek: CGFloat = 0, bodyWidth: CGFloat = 0,
        bodyHeight: CGFloat = 0
    ) -> (times: [Double], paths: [CGPath]) {
        let times = sampleTimes(spring: spring, framesPerSecond: framesPerSecond)
        let widths = sampleScalars(
            spring: spring, from: Double(wFrom), to: Double(wTo), times: times)
        let paths = widths.map { w -> CGPath in
            IslandPath.make(
                wL: CGFloat(w), wR: CGFloat(w), peek: peek, bodyWidth: bodyWidth,
                bodyHeight: bodyHeight, geometry: geometry
            ).path
        }
        return (times, paths)
    }

    /// Content-mask samples matching `sampleHullPaths` times.
    public static func sampleContentMasks(
        geometry: NotchGeometry, wFrom: CGFloat, wTo: CGFloat, spring: IslandSpring,
        times: [Double], peek: CGFloat = 0, bodyWidth: CGFloat = 0, bodyHeight: CGFloat = 0
    ) -> [CGPath] {
        let widths = sampleScalars(
            spring: spring, from: Double(wFrom), to: Double(wTo), times: times)
        return widths.map { w in
            IslandPath.make(
                wL: CGFloat(w), wR: CGFloat(w), peek: peek, bodyWidth: bodyWidth,
                bodyHeight: bodyHeight, geometry: geometry
            ).contentMask
        }
    }

    /// Rider translation samples (same times as the hull). Positive = out from the housing.
    public static func sampleRiderTranslations(
        spring: IslandSpring, from: Double, to: Double, times: [Double]
    ) -> [Double] {
        sampleScalars(spring: spring, from: from, to: to, times: times)
    }

    /// Samples one notch transition once, at its start (improve-notch-island D9): the shape at every display
    /// frame from `movement.startTime` until all four scalars stay within `tolerance` of the target (half a
    /// device pixel by default), then the target itself, so the layer's final model value never jumps.
    /// `times` are seconds from the transition's start; `shapes` are unclamped, `paths` are the silhouettes.
    public static func sampleTransition(
        _ movement: NotchShapeMovement, metrics: NotchMetrics, framesPerSecond: Double = 120,
        tolerance: Double? = nil
    ) -> NotchKeyframes {
        let dt = 1.0 / max(framesPerSecond, 1)
        let limit = tolerance ?? 0.5 / Double(max(1, metrics.scale))
        let start = movement.startTime
        let horizon = max(movement.spring.duration * 8, 1)
        let frames = Int((horizon / dt).rounded(.up))
        // The last frame still outside the tolerance (a retargeted spring can cross its target once); the
        // frame after it is the first that stays inside, and the target follows it.
        var lastOutside = -1
        for frame in 0...frames where !movement.isSettled(at: start + Double(frame) * dt, tolerance: limit) {
            lastOutside = frame
        }
        let count = lastOutside + 3
        var times: [Double] = []
        var shapes: [NotchShape] = []
        for frame in 0..<count {
            times.append(Double(frame) * dt)
            shapes.append(frame == count - 1 ? movement.target : movement.shape(at: start + Double(frame) * dt))
        }
        let paths = shapes.map { SilhouettePath.make(w: $0.w, d: $0.d, e: $0.e, r: $0.r, metrics: metrics) }
        return NotchKeyframes(times: times, shapes: shapes, paths: paths)
    }

    /// Builds a linear `CAKeyframeAnimation` for a path key path.
    public static func pathAnimation(
        keyPath: String, times: [Double], paths: [CGPath]
    ) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.calculationMode = .linear
        animation.values = paths
        animation.keyTimes = normalizedKeyTimes(times)
        animation.duration = times.last ?? 0
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        return animation
    }

    /// Builds a linear `CAKeyframeAnimation` for a scalar key path (for example translation.x).
    public static func scalarAnimation(
        keyPath: String, times: [Double], values: [Double]
    ) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.calculationMode = .linear
        animation.values = values.map { NSNumber(value: $0) }
        animation.keyTimes = normalizedKeyTimes(times)
        animation.duration = times.last ?? 0
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        return animation
    }

    /// Pre-built hotkey wing-out pack for one geometry (design.md T5).
    public static func hotkeyListeningPack(
        geometry: NotchGeometry, framesPerSecond: Double = 120
    ) -> HotkeyKeyframePack {
        let spring = IslandSpring.morph
        let times = sampleTimes(spring: spring, framesPerSecond: framesPerSecond)
        let wTo = HaloTokens.Island.wingCapturing
        let widths = sampleScalars(spring: spring, from: 0, to: Double(wTo), times: times)
        let hulls = widths.map { w -> CGPath in
            IslandPath.make(
                wL: CGFloat(w), wR: CGFloat(w), peek: 0, bodyWidth: 0, bodyHeight: 0,
                geometry: geometry
            ).path
        }
        let masks = widths.map { w -> CGPath in
            IslandPath.make(
                wL: CGFloat(w), wR: CGFloat(w), peek: 0, bodyWidth: 0, bodyHeight: 0,
                geometry: geometry
            ).contentMask
        }
        let riders = sampleRiderTranslations(spring: spring, from: 0, to: Double(wTo), times: times)
        return HotkeyKeyframePack(
            times: times, hullPaths: hulls, contentMasks: masks, riderTranslations: riders,
            spring: spring)
    }

    /// Builds 70 path keyframe sets (benchmark: median under 0.3 ms in release).
    public static func buildSeventyPathSets(geometry: NotchGeometry, framesPerSecond: Double = 120)
        -> Int
    {
        var count = 0
        for _ in 0..<70 {
            let pack = hotkeyListeningPack(geometry: geometry, framesPerSecond: framesPerSecond)
            count += pack.hullPaths.count
        }
        return count
    }

    private static func normalizedKeyTimes(_ times: [Double]) -> [NSNumber] {
        guard let end = times.last, end > 0 else {
            return times.map { _ in NSNumber(value: 0.0) }
        }
        return times.map { NSNumber(value: $0 / end) }
    }
}

/// Pre-cut hotkey keyframes for one display geometry (design.md T5).
public struct HotkeyKeyframePack {
    public var times: [Double]
    public var hullPaths: [CGPath]
    public var contentMasks: [CGPath]
    public var riderTranslations: [Double]
    public var spring: IslandSpring
}

/// One notch transition sampled at its start (improve-notch-island D9).
public struct NotchKeyframes {
    /// Seconds from the transition's start; the first is 0.
    public var times: [Double]
    /// The unclamped shape per time; the last is the target.
    public var shapes: [NotchShape]
    /// The silhouette per time.
    public var paths: [CGPath]

    /// The transition's length in seconds.
    public var duration: Double { times.last ?? 0 }

    /// The hull's `path` animation.
    public func pathAnimation(keyPath: String = "path") -> CAKeyframeAnimation {
        KeyframeSampler.pathAnimation(keyPath: keyPath, times: times, paths: paths)
    }
}
