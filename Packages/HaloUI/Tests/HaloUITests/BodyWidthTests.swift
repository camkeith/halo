import CoreGraphics
import HaloUI
import Testing

@Suite struct BodyWidthTests {
    private let n: CGFloat = 185

    @Test func couldntTypeIsStraightDropUnderCapturingWings() {
        // "Couldn't type" need 266.8 → 299 under 56/56; 320 at rest.
        let capturing = BodyWidth.width(
            need: 266.8, kind: .notice, wL: 56, wR: 56, n: n)
        #expect(capturing == 299)
        let rest = BodyWidth.width(need: 266.8, kind: .notice, wL: 0, wR: 0, n: n)
        #expect(rest == 320)
    }

    @Test func microphoneUnavailableUnderCapturingWings() {
        // "Microphone unavailable" 311.1 → 323 under 56/56.
        let b = BodyWidth.width(need: 311.1, kind: .notice, wL: 56, wR: 56, n: n)
        #expect(b == 323)
    }

    @Test func everyNoticeIs331UnderMeetingWings() {
        for need in [222.7, 232.9, 258.9, 266.8, 271.5, 311.1] as [CGFloat] {
            let b = BodyWidth.width(need: need, kind: .notice, wL: 72, wR: 72, n: n)
            #expect(b == 331, "need \(need) → \(b)")
        }
    }

    @Test func noticeIs320FlaskUnderBadgeWing() {
        let b = BodyWidth.width(need: 266.8, kind: .notice, wL: 24, wR: 0, n: n)
        #expect(b == 320)
    }

    @Test func dialUnderBadgeWingHasAsymmetricShoulders() {
        let b = BodyWidth.width(
            need: BodyWidth.dialNeed, kind: .dial, wL: 24, wR: 0, n: n)
        #expect(b == 299)
        let s = BodyWidth.shoulders(b: b, wL: 24, wR: 0, n: n)
        #expect(abs(s.left - 32) <= 0.5)
        #expect(abs(s.right - 56) <= 0.5)
    }

    @Test func air15CapturingDialGetsFourteenPointFiveShoulders() {
        let airN: CGFloat = 156
        let b = BodyWidth.width(
            need: BodyWidth.dialNeed, kind: .dial, wL: 56, wR: 56, n: airN)
        #expect(b == 299)
        let s = BodyWidth.shoulders(b: b, wL: 56, wR: 56, n: airN)
        #expect(abs(s.left - 14.5) <= 0.5)
        #expect(abs(s.right - 14.5) <= 0.5)
    }

    @Test func noShoulderBetweenZeroAndTwelve() {
        // Sweep a few asymmetric necks and notice needs.
        let cases: [(CGFloat, CGFloat, CGFloat)] = [
            (0, 0, 266.8), (56, 56, 266.8), (56, 56, 311.1), (72, 72, 222.7),
            (24, 0, 266.8), (40, 0, 299), (0, 40, 299), (56, 0, 299),
        ]
        for (wL, wR, need) in cases {
            let b = BodyWidth.width(need: need, kind: .notice, wL: wL, wR: wR, n: n)
            let s = BodyWidth.shoulders(b: b, wL: wL, wR: wR, n: n)
            for side in [s.left, s.right] {
                #expect(
                    side <= 0.01 || side >= BodyWidth.minimumShoulder - 0.01,
                    "shoulder \(side) for \(wL)/\(wR) need \(need) B \(b)")
            }
        }
    }

    @Test func dialAndDropSizes() {
        #expect(BodyWidth.dialHeightWithLast == 152)
        #expect(BodyWidth.dialHeightPlain == 124)
        #expect(BodyWidth.noticeHeight == 56)
        #expect(BodyWidth.dropHeight == 76)
        #expect(BodyWidth.dialNeed == 299)
        #expect(BodyWidth.dropNeed == 299)
    }
}
