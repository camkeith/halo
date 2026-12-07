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
        #expect(state.stepIndexLabel == "3 of 5 steps done, Accessibility, Input Monitoring skipped")
    }

    /// The spec's "Skipped steps on Complete" through the real flow: on macOS 26.1 a skipped Accessibility adds
    /// the Input Monitoring step, so Complete counts five steps with Any app.
    @Test func skippedAccessibilityOnComplete() {
        var inputs = F.completeClipboardOnly
        inputs.skipped = [.typing]
        let state = OnboardingModel.makeState(inputs)
        #expect(state.numberedSteps == [.microphone, .typing, .hotkey, .tryIt, .anywhere])
        #expect(state.stepIndexLabel == "4 of 5 steps done, Accessibility skipped")
    }

    @Test func chosenAppsOnlyOffersAllApps() {
        let state = OnboardingModel.makeState(F.typingChosenApps)
        #expect(state.primaryTitle == "Allow All Apps")
        #expect(state.secondaryButtons == [.keepChosenApps])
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
        let check: ModelCheckPhase?
        let line: String
    }

    nonisolated static let downloadingLine = "Waiting for the speech model to finish downloading."
    nonisolated static let installed = ModelReadiness.ready(URL(filePath: "/Models"))
    nonisolated static let waits: [Wait] = [
        Wait(
            readiness: nil, consent: false, check: nil,
            line: "The speech model isn't downloaded yet. Download Models gets it from Hugging Face."),
        Wait(readiness: nil, consent: true, check: nil, line: downloadingLine),
        Wait(
            readiness: .downloading(completedBytes: 1, totalBytes: 2), consent: true, check: nil,
            line: downloadingLine),
        Wait(readiness: .verifying, consent: true, check: nil, line: downloadingLine),
        Wait(
            readiness: .failed(.download(description: "offline")), consent: true, check: nil,
            line: "The speech model didn't download. Try Again starts the download again."),
        Wait(
            readiness: installed, consent: true, check: nil,
            line: "Parakeet Ultra is starting on this Mac. The first start takes up to a minute."),
        Wait(
            readiness: installed, consent: true, check: .failed(.loadFailed),
            line: "Parakeet Ultra couldn't start on this Mac."),
    ]

    @Test(arguments: waits)
    func waitingLine(_ wait: Wait) {
        let reason = WaitReason.from(
            readiness: wait.readiness, consent: wait.consent, engine: "Parakeet Ultra", check: wait.check)
        let state = OnboardingModel.makeState(F.tryIt(.waitingForModel(reason)))
        #expect(state.paragraph == wait.line)
    }

    @Test func noInputDevice() {
        let state = OnboardingModel.makeState(F.microphoneNoDevice)
        #expect(state.headline == "Connect a microphone.")
        #expect(state.bluetoothLine == nil)
    }

    /// AirPods as the default input with the built-in microphone present: Automatic uses the built-in one and says
    /// why (add-dictation D12). With AirPods as the only input, the Bluetooth quality notice stays.
    @Test func bluetoothInput() {
        let state = OnboardingModel.makeState(F.microphoneBluetooth)
        #expect(state.deviceLine == "Built-in Microphone")
        #expect(
            state.bluetoothLine
                == "Halo uses the built-in mic while AirPods Pro is connected, so your audio stays at full quality.")
        #expect(state.microphoneChoice.automaticTitle == "Automatic (Built-in Microphone)")
        var only = F.microphoneBluetooth
        only.environment = InputEnvironment(defaultInput: F.airPods, devices: [F.airPods], lidClosed: false)
        let alone = OnboardingModel.makeState(only)
        #expect(alone.deviceLine == "AirPods Pro")
        #expect(
            alone.bluetoothLine
                == "AirPods and other Bluetooth mics switch to call quality while Halo listens. "
                + "A wired or built-in mic sounds better.")
        #expect(OnboardingModel.makeState(F.microphoneGranted).bluetoothLine == nil)
    }

    @Test func globeKeyAbsent() {
        #expect(OnboardingModel.makeState(F.tryGlobeAdvice).headline == "Hold Control and Option and say hello.")
        #expect(OnboardingModel.makeState(F.tryReady).headline == "Hold Fn and say hello.")
    }
}
