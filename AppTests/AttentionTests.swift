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
        consent: Bool = true
    ) -> Bool {
        needsAttention(report: report, readiness: readiness, skipped: skipped, downloadConsent: consent)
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
