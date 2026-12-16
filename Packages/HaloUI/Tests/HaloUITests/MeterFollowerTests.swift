import Foundation
import HaloUI
import Testing

@Suite struct MeterFollowerTests {
    @Test func releaseCoefficientsMatchSpec() {
        let release = HaloTokens.Motion.liveRelease
        let at120 = MeterFollower.coefficient(tau: release, dt: 1.0 / 120.0)
        let at24 = MeterFollower.coefficient(tau: release, dt: 1.0 / 24.0)
        // Remaining = e^(-dt/tau); applied fraction = 1 - remaining.
        // Spec quotes remaining 0.933 / 0.707 → coefficients 0.067 / 0.293.
        #expect(abs((1 - at120) - 0.933) <= 0.002)
        #expect(abs((1 - at24) - 0.707) <= 0.002)
    }

    @Test func attackStepReachesSixtyThreePercentInFifteenMilliseconds() {
        var follower = MeterFollower(value: 0)
        // One 15 ms tick toward 1.0: one-pole reaches 1 - 1/e ≈ 0.632.
        _ = follower.tick(target: 1, dt: HaloTokens.Motion.liveAttack)
        #expect(abs(follower.value - (1 - exp(-1))) <= 0.02)
    }

    @Test func epsilonSkipsTinyWrites() {
        var follower = MeterFollower(value: 0.5, epsilon: 0.005)
        let changed = follower.tick(target: 0.5, dt: 1.0 / 120.0)
        #expect(!changed)
        #expect(follower.value == 0.5)
    }
}
