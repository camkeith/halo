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
