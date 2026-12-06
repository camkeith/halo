import CoreGraphics
import HaloUI
import Testing

@Suite struct KeyframeSamplerTests {
    private var geometry: NotchGeometry {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 0, width: 771, height: 32)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 32)
        let screen = NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left, auxiliaryTopRight: right)
        return NotchGeometry.make(screen)!
    }

    @Test func sampleTimesAreIdenticalAcrossHullMaskAndRiders() {
        let spring = IslandSpring.morph
        let fps = 120.0
        let times = KeyframeSampler.sampleTimes(spring: spring, framesPerSecond: fps)
        let hull = KeyframeSampler.sampleHullPaths(
            geometry: geometry, wFrom: 0, wTo: 56, spring: spring, framesPerSecond: fps)
        let masks = KeyframeSampler.sampleContentMasks(
            geometry: geometry, wFrom: 0, wTo: 56, spring: spring, times: times)
        let riders = KeyframeSampler.sampleRiderTranslations(spring: spring, from: 0, to: 56, times: times)
        #expect(hull.times == times)
        #expect(hull.paths.count == times.count)
        #expect(masks.count == times.count)
        #expect(riders.count == times.count)
        #expect(times.count > 10)
        #expect(times.first == 0)
        #expect(times.last! > 0.3)
    }

    @Test func hotkeyPackEndsAtCapturingWidth() {
        let pack = KeyframeSampler.hotkeyListeningPack(geometry: geometry)
        #expect(pack.hullPaths.count == pack.times.count)
        #expect(pack.contentMasks.count == pack.times.count)
        // Sampler stops at the 99.5 % point (0.5 % residual on the wing width).
        #expect(
            abs(pack.riderTranslations.last! - Double(HaloTokens.Island.wingCapturing)) <= Double(
                HaloTokens.Island.wingCapturing) * 0.006)
    }

    @Test func pathAnimationHasLinearCalculationMode() {
        let pack = KeyframeSampler.hotkeyListeningPack(geometry: geometry)
        let animation = KeyframeSampler.pathAnimation(keyPath: "path", times: pack.times, paths: pack.hullPaths)
        #expect(animation.calculationMode == .linear)
        #expect(animation.duration == pack.times.last!)
        #expect(animation.values?.count == pack.hullPaths.count)
    }
}

@Suite(
    .enabled(
        if: {
            #if DEBUG
                return false
            #else
                return true
            #endif
        }())) struct KeyframeSamplerBenchmark
{
    @Test func seventyPathSetsMedianUnderPointThreeMilliseconds() {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 0, width: 771, height: 32)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 32)
        let geometry = NotchGeometry.make(
            NotchScreenMetrics(
                frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left, auxiliaryTopRight: right))!
        var samples: [Double] = []
        for _ in 0..<20 {
            let start = ContinuousClock.now
            _ = KeyframeSampler.buildSeventyPathSets(geometry: geometry)
            let elapsed = start.duration(to: .now)
            samples.append(Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds))
        }
        samples.sort()
        let median = samples[samples.count / 2]
        #expect(median < 0.0003, "median \(median) s")
    }
}
