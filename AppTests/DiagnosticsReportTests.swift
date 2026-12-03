import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import Testing

@testable import Halo

/// Copy Report and the Diagnostics rows from fixed inputs (design.md D11).
@Suite @MainActor struct DiagnosticsReportTests {
    /// A report from fake probes: Microphone granted with a built-in device, typing not granted, Fn off.
    static let report = HealthReport.check(
        PermissionProbes(
            microphone: { .granted },
            inputDevice: {
                InputDevice(name: "Built-in Microphone", uid: "BuiltInMicrophoneDevice", transport: .builtIn)
            },
            accessibilityTrusted: { false }, allAppsTrusted: { nil }, listenAccess: { false },
            listenPreflight: { false }, postPreflight: { false }, fnUsage: { nil }, secureInput: { false },
            pasteboard: { .default }),
        facts: SystemFacts(
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0),
            signature: .certificate))

    static let inputs = DiagnosticsInputs(
        report: report,
        readiness: [
            ModelRegistry.parakeetUltra.id: .ready(URL(filePath: NSHomeDirectory()).appending(path: "Models")),
            ModelRegistry.s1MiniQ4KM.id: .failed(.fileSystem(description: "\(NSHomeDirectory())/Models")),
        ],
        speech: SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .notInstalled], appleLanguages: [.en]),
        checkedAt: Date(timeIntervalSince1970: 1_796_220_000))

    @Test func reportHasCodesAndNoPaths() {
        let text = DiagnosticsInputs.reportText(Self.inputs)
        #expect(text.hasPrefix("Halo Diagnostics"))
        #expect(text.contains("typing=notGranted"))
        #expect(text.contains("microphone=granted"))
        #expect(text.contains("model.s1-mini-q4km=failed fileSystem"))
        #expect(!text.contains(NSHomeDirectory()))
        // The device name can carry the user's name.
        #expect(!text.contains("Built-in Microphone"))
    }

    @Test func stateHasFourSectionsAndOneFixPerRow() {
        let state = DiagnosticsInputs.makeState(Self.inputs)
        #expect(state.sections.map(\.title) == ["Permissions", "Keyboard", "Models and speech", "System"])
        let rows = state.sections.flatMap(\.rows)
        let typing = rows.first { $0.id == "typing" }
        #expect(typing?.words == "Clipboard only · Accessibility")
        #expect(typing?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .open(.typing))
        let failed = rows.first { $0.id == "model.s1-mini-q4km" }
        #expect(failed?.consequence == "Couldn't save the model.")
        #expect(failed?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .install(ModelRegistry.s1MiniQ4KM.id))
    }

    @Test func staleTypingOffersQuitAndReopen() {
        var inputs = Self.inputs
        inputs.stale = [.typing]
        let typing = DiagnosticsInputs.makeState(inputs).sections.flatMap(\.rows).first { $0.id == "typing" }
        #expect(typing?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .quitAndReopen)
    }

    @Test func fixIdsRoundTrip() {
        for fix in [
            DiagnosticsFix.requestMicrophone, .quitAndReopen, .open(.inputMonitoring), .install("s1-mini-q4km"),
        ] {
            #expect(DiagnosticsFix(id: fix.id) == fix)
        }
    }
}
