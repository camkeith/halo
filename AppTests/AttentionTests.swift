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
                inputDevice: { InputDevice(name: "Built-in Microphone", isBluetooth: false) },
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
}
