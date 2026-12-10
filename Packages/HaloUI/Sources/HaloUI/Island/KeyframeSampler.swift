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
        // A retarget can initially move away from the target. Use the last frame outside the tolerance,
        // not the first frame inside it, so a small initial gap cannot end the transition early.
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

    private static func normalizedKeyTimes(_ times: [Double]) -> [NSNumber] {
        guard let end = times.last, end > 0 else {
            return times.map { _ in NSNumber(value: 0.0) }
        }
        return times.map { NSNumber(value: $0 / end) }
    }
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
