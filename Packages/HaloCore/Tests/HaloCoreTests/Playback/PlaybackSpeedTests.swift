import Foundation
import HaloCore
import Testing

@Suite struct PlaybackSpeedTests {
    @Test func theEightSpeedsAreOrdered() {
        #expect(PlaybackSpeed.allCases.map(\.rate) == [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3])
        #expect(PlaybackSpeed.allCases == PlaybackSpeed.allCases.sorted())
    }

    @Test func stepsClampAtBothEnds() {
        #expect(PlaybackSpeed.half.slower() == .half)
        #expect(PlaybackSpeed.triple.faster() == .triple)
        #expect(PlaybackSpeed.normal.faster() == .oneAndAQuarter)
        #expect(PlaybackSpeed.normal.slower() == .threeQuarters)
        #expect(PlaybackSpeed.double.faster() == .triple)
    }

    @Test func notchesRoundTripAndAreEvenlySpacedByIndex() {
        for (index, speed) in PlaybackSpeed.allCases.enumerated() {
            #expect(speed.notch == index)
            #expect(PlaybackSpeed(notch: index) == speed)
        }
        #expect(PlaybackSpeed(notch: -3) == .half)
        #expect(PlaybackSpeed(notch: 12) == .triple)
        // Spacing is by step index, so 2x to 3x is one notch like 1x to 1.25x.
        #expect(PlaybackSpeed.triple.notch - PlaybackSpeed.double.notch == 1)
        #expect(PlaybackSpeed.oneAndAQuarter.notch - PlaybackSpeed.normal.notch == 1)
    }

    @Test func labelsFollowTheLocale() {
        let us = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        #expect(PlaybackSpeed.oneAndAHalf.label(locale: us) == "1.5\u{00D7}")
        #expect(PlaybackSpeed.oneAndAHalf.label(locale: de) == "1,5\u{00D7}")
        #expect(PlaybackSpeed.normal.label(locale: us) == "1\u{00D7}")
        #expect(PlaybackSpeed.oneAndAQuarter.label(locale: us) == "1.25\u{00D7}")
        #expect(PlaybackSpeed.half.label(locale: de) == "0,5\u{00D7}")
        #expect(PlaybackSpeed.oneAndAHalf.accessibilityValue(locale: us) == "1.5x")
        #expect(PlaybackSpeed.oneAndAHalf.accessibilityValue(locale: de) == "1,5x")
    }

    @Test func storedValuesRoundTripAndUnknownIsNormal() {
        for speed in PlaybackSpeed.allCases { #expect(PlaybackSpeed(storedValue: speed.rawValue) == speed) }
        #expect(PlaybackSpeed(storedValue: 5) == .normal)
        #expect(PlaybackSpeed(storedValue: nil) == .normal)
        #expect(PlaybackKind.dictation.speedDefaultsKey == "player.speed.dictation")
        #expect(PlaybackKind.meeting.speedDefaultsKey == "player.speed.meeting")
    }

    @Test func onlyFourNotchesAreLabelled() {
        #expect(PlaybackSpeed.labelled == [.half, .normal, .double, .triple])
    }
}
