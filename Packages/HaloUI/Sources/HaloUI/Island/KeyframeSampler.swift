import CoreGraphics
import Foundation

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
        // One path family per transition (add-notch-membrane M7): Core Animation never interpolates between paths
        // of different element counts.
        let membrane = family(movement)
        let paths = shapes.map { SilhouettePath.make($0, membrane: membrane, metrics: metrics) }
        return NotchKeyframes(times: times, shapes: shapes, paths: paths, membrane: membrane)
    }

    /// The membrane form when the transition's start or its target has a swell or a tilt (M7).
    public static func family(_ movement: NotchShapeMovement) -> Bool {
        movement.shape(at: movement.startTime).usesMembraneForm || movement.target.usesMembraneForm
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
    /// True when every path is the membrane form (add-notch-membrane M7).
    public var membrane: Bool = false

    public init(times: [Double], shapes: [NotchShape], paths: [CGPath], membrane: Bool = false) {
        self.times = times
        self.shapes = shapes
        self.paths = paths
        self.membrane = membrane
    }

    /// Increase Contrast's lower edge opacity per time, from the same samples as the paths (M11).
    public var edgeOpacities: [CGFloat] { shapes.map { NotchMembrane.edgeOpacity(swell: $0.swell) } }

    /// The transition's length in seconds.
    public var duration: Double { times.last ?? 0 }
}
