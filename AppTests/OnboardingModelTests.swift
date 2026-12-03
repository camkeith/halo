import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The onboarding model with fakes (design.md D5, D12 "Injection"): no test requests a permission, opens System
/// Settings, starts the real microphone or writes the app's defaults. Delays are 10 ms and every wait has a 5 s
/// deadline, so no result depends on wall-clock timing.
@Suite @MainActor struct OnboardingModelTests {
    /// What the fake probes answer; tests flip it to simulate a grant in System Settings.
    @MainActor final class FakeSystem {
        var microphone = MicrophoneAccess.granted
        var trusted = false
        var listen = false
        var device: InputDevice? = InputDevice(name: "Built-in Microphone", isBluetooth: false)

        var probes: PermissionProbes {
            PermissionProbes(
                microphone: { self.microphone }, inputDevice: { self.device },
                accessibilityTrusted: { self.trusted }, allAppsTrusted: { nil }, listenAccess: { self.listen },
                listenPreflight: { false }, postPreflight: { false }, fnUsage: { 0 }, secureInput: { false },
                pasteboard: { .default })
        }
    }

    @MainActor final class FakeCapture: MicrophoneCapturing {
        var level = -30.0
        let events: AsyncStream<MicrophoneCaptureEvent>
        var started = 0
        var onStop: () -> Void = {}

        init() {
            events = AsyncStream { _ in }
        }

        func start() throws { started += 1 }
        func stop() { onStop() }
    }

    @MainActor final class FakeInstaller: ModelInstalling {
        var readiness: [ModelSpec.ID: ModelReadiness] = [:]
        var installed: [ModelSpec.ID] = []

        func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
            installed.append(id)
            return nil
        }
    }

    /// Records every effect and guide call.
    @MainActor final class Recorder {
        var opened: [SystemSettingsPane] = []
        var guides: [SystemSettingsPane] = []
        var prompts = 0
        var listenRequests = 0
        var microphoneRequests = 0
        var activations = 0
        var allowed = 0

        var effects: OnboardingEffects {
            OnboardingEffects(
                openPane: { self.opened.append($0) },
                requestMicrophone: {
                    self.microphoneRequests += 1
                    return false
                },
                promptTyping: { self.prompts += 1 }, requestPostEvent: {}, requestListen: { self.listenRequests += 1 },
                activate: { self.activations += 1 }, quitAndReopen: {})
        }

        var guide: GuidePresenter {
            GuidePresenter(
                show: { pane, _, _ in self.guides.append(pane) }, markAllowed: { self.allowed += 1 }, close: {})
        }
    }

    /// One model on macOS 26.1 at `step`, in a defaults suite removed by `cleanUp`.
    @MainActor final class Harness {
        let system = FakeSystem()
        let recorder = Recorder()
        let capture = FakeCapture()
        let installer = FakeInstaller()
        let suiteName = "OnboardingModelTests.\(UUID().uuidString)"
        let progress: OnboardingProgress
        let monitor: HealthMonitor
        let model: OnboardingModel

        init(step: OnboardingStep, configure: (FakeSystem) -> Void = { _ in }, staleDelay: Duration = .seconds(5)) {
            configure(system)
            progress = OnboardingProgress(defaults: UserDefaults(suiteName: suiteName)!)
            progress.step = step
            monitor = HealthMonitor(
                probes: system.probes,
                facts: SystemFacts(
                    osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0),
                    signature: .certificate),
                pollInterval: .milliseconds(10))
            let capture = capture
            model = OnboardingModel(
                progress: progress, monitor: monitor, effects: recorder.effects, guide: recorder.guide,
                makeCapture: { capture }, installer: installer,
                prepare: { throw SpeechServiceError.sessionNotFound }, appName: "Halo",
                advanceDelay: .milliseconds(10), staleDelay: staleDelay, meterInterval: .milliseconds(10))
            model.windowDidShow()
        }

        func cleanUp() {
            model.windowDidClose()
            progress.defaults.removePersistentDomain(forName: suiteName)
        }
    }

    /// Polls `condition` every 5 ms until it holds or 5 s pass.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func typingGrantedInSettingsAdvances() async {
        let harness = Harness(step: .typing)
        defer { harness.cleanUp() }
        #expect(harness.model.state.currentStep == .typing)
        // First press: the system prompt and the guide; second press: the pane and the guide (D5).
        harness.model.actions.primary()
        #expect(harness.recorder.prompts == 1)
        #expect(harness.recorder.opened.isEmpty)
        harness.model.actions.primary()
        #expect(harness.recorder.opened == [.typing])
        #expect(harness.recorder.guides == [.typing, .typing])

        harness.system.trusted = true
        #expect(await eventually { harness.model.state.currentStep == .tryIt })
        #expect(harness.recorder.allowed >= 1)
        #expect(harness.recorder.activations >= 1)
        #expect(harness.progress.step == .tryIt)
    }

    @Test func continueOnMicrophoneStopsTheCaptureFirst() async {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        #expect(harness.capture.started == 1)
        var order: [String] = []
        harness.capture.onStop = { order.append("stop on \(harness.model.state.currentStep.rawValue)") }
        harness.model.actions.primary()
        order.append("now on \(harness.model.state.currentStep.rawValue)")
        #expect(order.first == "stop on microphone")
        #expect(order.last == "now on typing")
    }

    @Test func staleAfterReturnOnTypingAndHotkey() async {
        for step in [OnboardingStep.typing, .hotkey] {
            let harness = Harness(step: step, staleDelay: .milliseconds(50))
            defer { harness.cleanUp() }
            harness.model.actions.primary()
            harness.model.applicationDidBecomeActive()
            #expect(await eventually { harness.model.state.permission == .stale })
            #expect(harness.model.state.primaryButton == .quitAndReopen)
        }
    }

    @Test func microphoneNeverGoesStale() async {
        let harness = Harness(
            step: .microphone, configure: { $0.microphone = .notDetermined }, staleDelay: .milliseconds(50))
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(await eventually { harness.recorder.microphoneRequests == 1 })
        harness.model.applicationDidBecomeActive()
        let deadline = ContinuousClock.now + .milliseconds(250)
        while ContinuousClock.now < deadline {
            #expect(harness.model.state.permission != .stale)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func escapeOnAPermissionStepChangesNothing() {
        let harness = Harness(step: .typing)
        defer { harness.cleanUp() }
        let before = harness.model.state
        harness.model.actions.cancelRecording()
        #expect(harness.model.state == before)
    }

    @Test func notNowStoresTheSkipAndAdvances() {
        let harness = Harness(step: .typing)
        defer { harness.cleanUp() }
        harness.model.actions.notNow()
        #expect(harness.progress.skipped == [.typing])
        #expect(harness.model.state.currentStep == .hotkey)
        #expect(harness.model.state.numberedSteps == [.microphone, .typing, .hotkey, .tryIt])
    }

    @Test func inputMonitoringRequestsThenOpensThePane() {
        let harness = Harness(step: .hotkey)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(harness.recorder.listenRequests == 1)
        #expect(harness.recorder.opened == [.inputMonitoring])
        #expect(harness.recorder.guides == [.inputMonitoring])
    }
}
