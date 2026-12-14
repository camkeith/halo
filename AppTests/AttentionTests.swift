import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The status item's attention rule (design.md D11, health-checks spec "Attention after onboarding").
@Suite @MainActor struct AttentionTests {
    /// A report from fake probes; by default everything is granted on macOS 26.1.
    static func report(
        minor: Int = 1, major: Int = 26, microphone: MicrophoneAccess = .granted, trusted: Bool = true,
        inputMonitoring: Bool = true
    ) -> HealthReport {
        HealthReport.check(
            PermissionProbes(
                microphone: { microphone },
                inputDevice: {
                    InputDevice(name: "Built-in Microphone", uid: "BuiltInMicrophoneDevice", transport: .builtIn)
                },
                accessibilityTrusted: { trusted },
                allAppsTrusted: { major > 27 || (major == 27 && minor >= 3) ? true : nil },
                listenAccess: { inputMonitoring }, listenPreflight: { false }, postPreflight: { false },
                fnUsage: { 0 }, secureInput: { false }, pasteboard: { .default }),
            facts: SystemFacts(
                osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0),
                signature: .certificate))
    }

    static let ready: [ModelSpec.ID: ModelReadiness] = Dictionary(
        uniqueKeysWithValues: ModelRegistry.onboarding.map { ($0.id, .ready(URL(filePath: "/tmp/m"))) })

    func attention(
        _ report: HealthReport, readiness: [ModelSpec.ID: ModelReadiness] = ready, skipped: Set<OnboardingStep> = [],
        consent: Bool = true, models: [String] = ModelRegistry.onboarding.map(\.id)
    ) -> Bool {
        needsAttention(
            report: report, readiness: readiness, skipped: skipped, downloadConsent: consent, selectedModelIDs: models)
    }

    @Test func allGrantedNeedsNothing() {
        #expect(!attention(Self.report()))
    }

    @Test func microphoneDeniedAlwaysNeedsAttention() {
        #expect(attention(Self.report(microphone: .denied)))
        #expect(attention(Self.report(microphone: .denied), skipped: [.microphone]))
    }

    @Test func typingNotGrantedUnlessSkipped() {
        #expect(!attention(Self.report(trusted: false), skipped: [.typing]))
        #expect(attention(Self.report(trusted: false)))
    }

    @Test func hotkeyOnlyWhereTheFlowNeedsIt() {
        var report = Self.report(inputMonitoring: false)
        report.hotkeyReady = false
        #expect(report.scope == .full)
        #expect(!attention(report))
        let protectionOverride = Self.report(minor: 3, major: 27, inputMonitoring: false)
        #expect(attention(protectionOverride))
        #expect(!attention(protectionOverride, skipped: [.hotkey]))
    }

    /// macOS can refuse the key listener while its permission reads granted (add-dictation D13); the dictation key then
    /// does nothing, so the menu asks for attention unless the hotkey step was skipped (QA DIAG-8).
    @Test func aRefusedKeyListenerNeedsAttention() {
        let report = Self.report()
        #expect(report.hotkeyReady)
        func attention(_ listener: ListenerState, skipped: Set<OnboardingStep> = []) -> Bool {
            needsAttention(
                report: report, readiness: Self.ready, skipped: skipped, downloadConsent: true, listener: listener)
        }
        #expect(attention(.failed))
        #expect(!attention(.failed, skipped: [.hotkey]))
        #expect(!attention(.listening))
        #expect(!attention(.off))
    }

    @Test func modelsOnlyAfterConsent() {
        var failed = Self.ready
        failed[ModelRegistry.s1MiniQ4KM.id] = .failed(.download(description: "offline"))
        #expect(attention(Self.report(), readiness: failed, consent: true))
        #expect(!attention(Self.report(), readiness: [:], consent: false))
        var downloading = Self.ready
        downloading[ModelRegistry.parakeetUltra.id] = .downloading(completedBytes: 1, totalBytes: 2)
        #expect(!attention(Self.report(), readiness: downloading, consent: true))
    }

    // MARK: Failed checks (add-model-self-test D11)

    @Test("failedChecks raises attention for a selected model") func failedCheckOfASelectedModel() {
        let ultra = ModelRegistry.parakeetUltra.id
        #expect(
            needsAttention(
                report: Self.report(), readiness: Self.ready, skipped: [], downloadConsent: true,
                failedChecks: [ultra]))
    }

    @Test("failedChecks of an unselected model does not raise attention") func failedCheckOfAnUnselectedModel() {
        #expect(
            !needsAttention(
                report: Self.report(), readiness: Self.ready, skipped: [], downloadConsent: true,
                selectedModelIDs: ModelRegistry.onboarding.map(\.id),
                failedChecks: [ModelRegistry.parakeetV2.id, ModelSelfTestStore.appleSpeechID]))
    }

    @Test("a passed check does not raise attention") func passedCheckNeedsNothing() {
        #expect(
            !needsAttention(
                report: Self.report(), readiness: Self.ready, skipped: [], downloadConsent: true, failedChecks: []))
    }
    /// A word boosting check that was never downloaded, and a first-run model removed in Settings (which the
    /// launch resume leaves out), do not keep "Halo Needs Attention" up forever (review of #184).
    @Test func removedAndSettingsOnlyModelsNeedNoAttention() {
        let suite = "AttentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let progress = OnboardingProgress(defaults: defaults)
        let ultra = ModelRegistry.parakeetUltra.id
        let boosting = ModelRegistry.parakeetCtc110m.id
        let choice = DownloadChoice(progress: progress, memoryBytes: 16 * HardwareModelTiers.gibibyte)
        choice.toggle(boosting)
        var readiness = Self.ready
        readiness[boosting] = .missing
        #expect(choice.installOrder.contains(boosting))
        #expect(!choice.attentionOrder.contains(boosting))
        #expect(!attention(Self.report(), readiness: readiness, models: choice.attentionOrder))

        readiness[ultra] = .missing
        #expect(attention(Self.report(), readiness: readiness, models: choice.attentionOrder))
        progress.removedModels = [ultra]
        #expect(choice.installOrder.contains(ultra))
        #expect(!attention(Self.report(), readiness: readiness, models: choice.attentionOrder))
    }

    /// The status item keeps Open Halo once onboarding is complete, and Halo Needs Attention replaces Diagnostics…
    /// (which it opens) instead of Open Halo, so no two items open the same window (D11).
    @Test func statusMenuLayout() {
        typealias Layout = StatusItemController.Layout
        #expect(
            Layout.make(attention: false, onboardingComplete: false)
                == Layout(lead: "Finish Setting Up Halo…", showsOpenHalo: false, showsDiagnostics: true))
        #expect(
            Layout.make(attention: true, onboardingComplete: true)
                == Layout(lead: "Halo Needs Attention", showsOpenHalo: true, showsDiagnostics: false))
        #expect(
            Layout.make(attention: false, onboardingComplete: true)
                == Layout(lead: nil, showsOpenHalo: true, showsDiagnostics: true))
    }
}
