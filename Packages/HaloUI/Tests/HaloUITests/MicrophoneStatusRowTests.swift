import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct MicrophoneStatusRowTests {
    @Test func verdictMustStandForOneSecond() {
        var announcements = MicrophoneStatusAnnouncements()
        let quiet = status(.tooQuiet)
        #expect(announcements.announcement(for: quiet, stoodFor: .milliseconds(999)) == nil)
        #expect(announcements.announcement(for: quiet, stoodFor: .seconds(1)) == quiet?.text)
        #expect(announcements.announcement(for: quiet, stoodFor: .seconds(2)) == nil)
    }

    @Test func verdictsAreNotRepeatedWhenTheLevelHoversAtTheQuietEdge() {
        var announcements = MicrophoneStatusAnnouncements()
        for (index, verdict) in [LevelVerdict.tooQuiet, .good, .tooQuiet, .good].enumerated() {
            let current = status(verdict)
            let expected = index < 2 ? current?.text : nil
            #expect(announcements.announcement(for: current, stoodFor: .seconds(1)) == expected)
        }
    }

    @Test func proofLinesAreAnnouncedByTheWindowOnly() {
        var announcements = MicrophoneStatusAnnouncements()
        for phase: MicrophonePhase in [.heard, .noSound] {
            let proof = status(nil, phase: phase)
            #expect(proof != nil)
            #expect(announcements.announcement(for: proof, stoodFor: .seconds(2)) == nil)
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
