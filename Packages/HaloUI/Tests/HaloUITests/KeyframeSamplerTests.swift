import CoreGraphics
import HaloUI
import Testing

@Suite struct KeyframeSamplerTests {
    @Test func sampleTimesAndScalarsShareOneClock() {
        let spring = IslandSpring.morph
        let times = KeyframeSampler.sampleTimes(spring: spring, framesPerSecond: 120)
        let widths = KeyframeSampler.sampleScalars(spring: spring, from: 0, to: 56, times: times)
        #expect(widths.count == times.count)
        #expect(times.count > 10)
        #expect(times.first == 0)
        #expect(times.last! > 0.3)
        #expect(widths.first == 0)
        // Sampler stops at the 99.5 % point (0.5 % residual on the wing width).
        #expect(abs(widths.last! - 56) <= 56 * 0.006)
    }

    @Test func pathAnimationHasLinearCalculationMode() {
        let times = [0, 0.1, 0.2]
        let paths = [0, 10, 20].map { CGPath(rect: CGRect(x: 0, y: 0, width: $0, height: 10), transform: nil) }
        let animation = KeyframeSampler.pathAnimation(keyPath: "path", times: times, paths: paths)
        #expect(animation.calculationMode == .linear)
        #expect(animation.duration == 0.2)
        #expect(animation.values?.count == paths.count)
        #expect(animation.keyTimes?.map(\.doubleValue) == [0, 0.5, 1])
    }
}
