import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct MicrophoneStatusRowTests {
    @Test func verdictMustStandForOneSecond() throws {
        var announcements = MicrophoneStatusAnnouncements()
        let quiet = try #require(status(.tooQuiet))
        let start = ContinuousClock.now
        #expect(announcements.announcement(for: quiet, since: start, at: start + .milliseconds(999)) == nil)
        #expect(announcements.announcement(for: quiet, since: start, at: start + .seconds(1)) == quiet.text)
        #expect(announcements.announcement(for: quiet, since: start, at: start + .seconds(30)) == nil)
    }

    @Test func verdictsAreNotRepeatedWhenTheLevelHoversAtTheQuietEdge() throws {
        var announcements = MicrophoneStatusAnnouncements()
        let start = ContinuousClock.now
        for (index, verdict) in [LevelVerdict.tooQuiet, .good, .tooQuiet, .good].enumerated() {
            let current = try #require(status(verdict))
            let expected = index < 2 ? current.text : nil
            let appeared = start + .seconds(2 * index)
            #expect(announcements.announcement(for: current, since: appeared, at: appeared + .seconds(1)) == expected)
        }
    }

    @Test func replacementDeviceCanAnnounceTheSameWarningAfterStatusClears() throws {
        var announcements = MicrophoneStatusAnnouncements()
        var state = listeningState()
        state.microphonePhase = .heard
        state.levelVerdict = .tooLoud
        let deviceA = try #require(state.microphoneStatus)
        #expect(deviceA.text == LevelVerdict.tooLoud.line)
        let start = ContinuousClock.now
        #expect(announcements.announcement(for: deviceA, since: start, at: start + .seconds(1)) == deviceA.text)

        state.deviceName = "Replacement Microphone"
        state.microphonePhase = .listening
        state.levelVerdict = nil
        #expect(state.showsMicrophoneMeter)
        #expect(state.microphoneStatus == nil)
        announcements.reset()

        state.levelVerdict = .tooLoud
        let deviceB = try #require(state.microphoneStatus)
        #expect(deviceB == deviceA)
        let replacementStart = start + .seconds(2)
        #expect(
            announcements.announcement(for: deviceB, since: replacementStart, at: replacementStart + .milliseconds(999))
                == nil)
        #expect(
            announcements.announcement(for: deviceB, since: replacementStart, at: replacementStart + .seconds(1))
                == deviceB.text)
    }

    @Test func warningCanRecurAfterAnotherStableVerdict() throws {
        var announcements = MicrophoneStatusAnnouncements()
        let quiet = try #require(status(.tooQuiet))
        let good = try #require(status(.good))
        let start = ContinuousClock.now
        #expect(announcements.announcement(for: quiet, since: start, at: start + .seconds(1)) == quiet.text)
        #expect(announcements.announcement(for: good, since: start + .seconds(2), at: start + .seconds(3)) == good.text)
        let recurrence = start + .seconds(12)
        #expect(announcements.announcement(for: quiet, since: recurrence, at: recurrence + .seconds(1)) == quiet.text)
    }

    @Test func proofLinesAreAnnouncedByTheWindowOnly() throws {
        var announcements = MicrophoneStatusAnnouncements()
        let start = ContinuousClock.now
        for phase: MicrophonePhase in [.heard, .noSound] {
            let proof = try #require(status(nil, phase: phase))
            #expect(announcements.announcement(for: proof, since: start, at: start + .seconds(2)) == nil)
        }
    }

    private func status(
        _ verdict: LevelVerdict?, phase: MicrophonePhase = .listening
    ) -> OnboardingViewState.MicrophoneStatus? {
        var state = listeningState()
        state.levelVerdict = verdict
        state.microphonePhase = phase
        return state.microphoneStatus
    }

    @Test func firstSoundDoesNotMoveTheColumn() {
        var state = listeningState()
        #expect(state.showsMicrophoneMeter)
        // Check the requested 280 pt and a narrower proposal where the quiet copy actually wraps.
        for width: CGFloat in [280, 200] {
            func height() -> CGFloat {
                NSHostingView(
                    rootView: MicrophoneStepBody(state: state, actions: OnboardingActions()).frame(width: width)
                ).fittingSize.height
            }
            let reserved = height()
            for verdict: LevelVerdict in [.tooQuiet, .good, .tooLoud] {
                state.levelVerdict = verdict
                #expect(height() == reserved, "\(verdict) at \(width) pt")
            }
            state.levelVerdict = nil
            state.microphonePhase = .heard
            #expect(height() == reserved)
            state.microphonePhase = .listening
        }
    }

    private func listeningState() -> OnboardingViewState {
        var state = OnboardingViewState(
            currentStep: .microphone, numberedSteps: [.microphone], typingListName: "Accessibility", appName: "Halo")
        state.permission = .granted
        state.deviceName = "Built-in Microphone"
        state.microphonePhase = .listening
        return state
    }
}
