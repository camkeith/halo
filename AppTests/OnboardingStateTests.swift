import Foundation
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// `OnboardingModel.makeState` driven with fake inputs (design.md D15): the copy each regime, skip, device and ledger
/// state shows. There is no accessibility tree-walk test (D14, K15); the strings are state, tested here and in
/// `HaloUITests`.
@Suite @MainActor struct OnboardingStateTests {
    private typealias F = OnboardingFixtures

    @Test func deviceControlNeverSaysAccessibility() {
        let state = OnboardingModel.makeState(F.typingMacOS27)
        let names = state.numberedSteps.map { state.name(of: $0) }
        let texts = [state.headline, state.paragraph ?? "", state.stepIndexLabel] + names + state.guideLines
        #expect(!state.guideLines.isEmpty)
        for text in texts {
            #expect(!text.contains("Accessibility"), "\(text)")
        }
    }

    @Test func skippedTypingReadsClipboardOnly() throws {
        let state = OnboardingModel.makeState(F.completeClipboardOnly)
        let typing = try #require(state.completion.first { $0.name == "Typing" })
        #expect(typing.value == "Clipboard only")
        #expect(state.isDone(.typing) == false)
    }

    @Test func chosenAppsOnlyOffersAllApps() {
        let state = OnboardingModel.makeState(F.typingChosenApps)
        #expect(state.primaryTitle == "Allow All Apps")
        #expect(state.secondaryTitle == "Keep Chosen Apps")
    }

    @Test func microphoneDenied() {
        let state = OnboardingModel.makeState(F.microphoneDenied)
        #expect(state.headline == "Halo can't hear you yet.")
        #expect(state.primaryTitle == "Open System Settings")
    }

    @Test func microphoneSkippedAtTryIt() {
        let state = OnboardingModel.makeState(F.tryMicrophoneNeeded)
        #expect(state.tryPhase == .microphoneNeeded(denied: false))
        #expect(state.isDone(.microphone) == false)
    }

    /// Parakeet Ultra's ledger state while no engine can serve, and the D10 waiting line it gives.
    struct Wait: Sendable {
        let readiness: ModelReadiness?
        let consent: Bool
        let engine: EngineReadiness
        let line: String
    }

    nonisolated static let downloadingLine = "Waiting for the speech model. It's downloading on the left."
    nonisolated static let installed = ModelReadiness.ready(URL(filePath: "/Models"))
    nonisolated static let waits: [Wait] = [
        Wait(
            readiness: nil, consent: false, engine: .loading,
            line: "The speech model isn't downloaded yet. Use Download on the left."),
        Wait(readiness: nil, consent: true, engine: .loading, line: downloadingLine),
        Wait(
            readiness: .downloading(completedBytes: 1, totalBytes: 2), consent: true, engine: .loading,
            line: downloadingLine),
        Wait(readiness: .verifying, consent: true, engine: .loading, line: downloadingLine),
        Wait(
            readiness: .failed(.download(description: "offline")), consent: true, engine: .loading,
            line: "The speech model didn't download. Use Try Again on the left."),
        Wait(
            readiness: installed, consent: true, engine: .loading,
            line: "Parakeet Ultra is starting on this Mac. The first start takes up to a minute."),
        Wait(readiness: installed, consent: true, engine: .failed, line: "Parakeet Ultra couldn't start."),
    ]

    @Test(arguments: waits)
    func waitingLine(_ wait: Wait) {
        let reason = WaitReason.from(ultra: wait.readiness, consent: wait.consent, engine: wait.engine)
        let state = OnboardingModel.makeState(F.tryIt(.waitingForModel(reason)))
        #expect(state.paragraph == wait.line)
    }

    @Test func noInputDevice() {
        let state = OnboardingModel.makeState(F.microphoneNoDevice)
        #expect(state.headline == "Connect a microphone.")
        #expect(state.bluetoothLine == nil)
    }

    @Test func bluetoothInput() {
        let state = OnboardingModel.makeState(F.microphoneBluetooth)
        #expect(state.deviceLine == "AirPods Pro")
        #expect(
            state.bluetoothLine
                == "AirPods and other Bluetooth mics switch to call quality while Halo listens. "
                + "A wired or built-in mic sounds better.")
        #expect(OnboardingModel.makeState(F.microphoneGranted).bluetoothLine == nil)
    }

    @Test func globeKeyAbsent() {
        #expect(OnboardingModel.makeState(F.tryGlobeAdvice).headline == "Hold Control and Option and say hello.")
        #expect(OnboardingModel.makeState(F.tryReady).headline == "Hold Fn and say hello.")
    }
}
