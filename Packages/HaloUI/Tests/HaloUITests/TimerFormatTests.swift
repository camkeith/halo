import AppKit
import Foundation
import HaloUI
import Testing

@Suite struct TimerFormatTests {
    @Test func dictationFormats() {
        #expect(TimerFormat.dictation(5) == "00:05")
        #expect(TimerFormat.dictation(59 * 60 + 59) == "59:59")
        #expect(TimerFormat.dictation(62 * 60 + 10) == "1:02:10")
    }

    @Test func meetingFormats() {
        #expect(TimerFormat.meeting(42 * 60 + 10) == "0:42:10")
        #expect(TimerFormat.meeting(3600 + 2) == "1:00:02")
    }

    @Test func passingOneHourWidensTheWingsOnce() {
        var machine = IslandMachine()
        _ = machine.handle(.hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: nil))
        let before = machine.handle(.tick(elapsed: 3_599))
        #expect(before.leading == HaloTokens.Island.wingCapturing)
        #expect(TimerFormat.dictation(3_599) == "59:59")
        let hour = machine.handle(.tick(elapsed: 3_600))
        #expect(hour.leading == HaloTokens.Island.wingMeeting)
        #expect(hour.token == .morph)
        let again = machine.handle(.tick(elapsed: 3_602))
        #expect(again.leading == HaloTokens.Island.wingMeeting)
        #expect(again.token == .none)
        #expect(TimerFormat.meeting(3_602) == "1:00:02")
    }
}

@Suite struct LatencyFigureTests {
    @Test func threeFormats() {
        #expect(TimerFormat.latency(0.38) == "0.38 s")
        #expect(TimerFormat.latency(12.4) == "12.4 s")
        #expect(TimerFormat.latency(125) == "2:05")
    }

    @Test func pointThreeEightWidthNearSpec() throws {
        try HaloFonts.registerBundledFonts()
        let width = LatencyFigure.width(seconds: 0.38)
        #expect(abs(width - 37.4) <= 0.5)
        let names = LatencyFigure.postScriptNames(seconds: 0.38)
        #expect(!names.isEmpty)
        #expect(names.allSatisfy { !$0.localizedCaseInsensitiveContains("Menlo") })
        #expect(names.contains { $0.localizedCaseInsensitiveContains("Martian") })
        #expect(LatencyFigure.attributed(seconds: 0.38).string.contains("\u{2009}"))
    }
}
