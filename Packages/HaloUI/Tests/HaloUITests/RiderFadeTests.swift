import CoreGraphics
import HaloUI
import Testing

@Suite struct RiderFadeTests {
    @Test func opacityCurveMatchesSpec() {
        let d0: CGFloat = 56
        let g: CGFloat = 8
        // Fully opaque for the first half of travel to the zero point (d = g + 0.5(d0-g) … d0).
        let halfPoint = g + 0.5 * (d0 - g)  // 32
        #expect(RiderFade.opacity(d: d0, d0: d0, g: g) == 1)
        #expect(RiderFade.opacity(d: halfPoint, d0: d0, g: g) == 1)
        #expect(RiderFade.opacity(d: (halfPoint + d0) / 2, d0: d0, g: g) == 1)

        // Three quarters of the way to the zero point: linear 0.5 → opacity 0.25.
        let threeQuarters = g + 0.25 * (d0 - g)  // 20
        let atThreeQuarters = RiderFade.opacity(d: threeQuarters, d0: d0, g: g)
        #expect(abs(atThreeQuarters - 0.25) <= 0.001)

        // Zero when d = g (farthest glyph still wholly outside).
        #expect(RiderFade.opacity(d: g, d0: d0, g: g) == 0)
        #expect(RiderFade.opacity(d: g - 1, d0: d0, g: g) == 0)
    }

    @Test func computedFrameLandAndRetractNeverShowLoneGlyph() {
        // Riders: timer 00:05 (~39 pt), figure 0.38 s (~37.4), mark 12.8, dot 8, destination 16.
        let glyphs: [(name: String, width: CGFloat, wing: CGFloat)] = [
            ("timer", 39.0, 56),
            ("figure", 37.4, 56),
            ("mark", 12.8, 56),
            ("dot", 8.0, 24),
            ("destination", 16.0, 56),
        ]
        let fps = 120.0
        let dt = 1.0 / fps
        for rider in glyphs {
            for spring in [IslandSpring.landLike, IslandSpring.retract] {
                let times = KeyframeSampler.sampleTimes(
                    spring: spring, framesPerSecond: fps, from: Double(rider.wing), to: 0)
                let positions = KeyframeSampler.sampleScalars(
                    spring: spring, from: Double(rider.wing), to: 0, times: times)
                let d0 = rider.wing
                let g = rider.width
                for (t, pos) in zip(times, positions) {
                    _ = t
                    _ = dt
                    let d = CGFloat(pos)
                    let opacity = RiderFade.opacity(d: d, d0: d0, g: g)
                    // When only the farthest glyph (or part of it) remains outside, opacity is 0.
                    if d <= g {
                        #expect(
                            opacity == 0,
                            "\(rider.name) opacity \(opacity) at d=\(d) g=\(g)")
                    }
                }
            }
        }
    }

    @Test func snapHomeWithinOnePoint() {
        #expect(RiderFade.shouldSnapHome(distanceFromHome: 0.5))
        #expect(RiderFade.shouldSnapHome(distanceFromHome: 1))
        #expect(!RiderFade.shouldSnapHome(distanceFromHome: 1.01))
        #expect(RiderFade.shouldSnapHome(distanceFromHome: -0.9))
    }
}

extension IslandSpring {
    /// `land` duration 0.18, bounce 0 (HaloTokens.Motion.land).
    fileprivate static let landLike = IslandSpring(duration: HaloTokens.Motion.land, bounce: 0)
}
