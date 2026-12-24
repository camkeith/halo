import AppKit
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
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

    /// From macOS 27 without Allow, the clipboard row says what Halo cannot do and names the setting (voice commands
    /// round 2, note 6); before 27, or with Allow, it says nothing more.
    @Test func theClipboardRowNamesTheSettingOnlyWhenItLimitsHalo() {
        let line = DiagnosticsInputs.clipboardConsequence(osVersion: "27.3", access: .default)
        #expect(line?.contains("Paste from Other Apps") == true)
        #expect(line?.contains("undo a voice command") == true)
        #expect(DiagnosticsInputs.clipboardConsequence(osVersion: "27.3", access: .ask) != nil)
        #expect(DiagnosticsInputs.clipboardConsequence(osVersion: "27.3", access: .alwaysAllow) == nil)
        #expect(DiagnosticsInputs.clipboardConsequence(osVersion: "26.1", access: .default) == nil)
    }

    @Test func reportHasCodesAndNoPaths() {
        let text = DiagnosticsInputs.reportText(Self.inputs)
        #expect(text.hasPrefix("Halo Diagnostics"))
        #expect(text.contains("typing=notGranted"))
        #expect(text.contains("microphone=granted"))
        #expect(text.contains("model.s1-mini-q4km=failed fileSystem"))
        #expect(!text.contains(NSHomeDirectory()))
        // The device name can carry the user's name.
        #expect(!text.contains("Built-in Microphone"))
        // add-personalization D16: word boosting's state as a code; no dictionary word reaches the report.
        #expect(text.contains("boosting=notInstalled"))
        var failed = Self.inputs
        failed.speech?.boosting = .failed(description: "\(NSHomeDirectory())/Models Szaphir")
        let failedText = DiagnosticsInputs.reportText(failed)
        #expect(failedText.contains("boosting=failed"))
        #expect(!failedText.contains(NSHomeDirectory()))
        for word in ["Szaphir", "pgvector", "Safeer"] {
            #expect(!failedText.contains(word))
        }
    }

    /// A space failure gives its kind only: the byte counts include the volume's free space, which the Privacy Policy
    /// says Halo never stores or copies out (update-legal-terms, audit round 4, finding 5).
    @Test func spaceFailureReportHasNoByteCounts() {
        var inputs = Self.inputs
        inputs.readiness[ModelRegistry.s1MiniQ4KM.id] = .failed(
            .insufficientSpace(requiredBytes: 2_173_741_824, availableBytes: 1_500_000_000))
        let text = DiagnosticsInputs.reportText(inputs)
        #expect(text.contains("model.s1-mini-q4km=failed space\n"))
        #expect(!text.contains("2173741824"))
        #expect(!text.contains("1500000000"))
    }

    @Test func reportHasTheCleanupCodeAndNoText() {
        var inputs = Self.inputs
        inputs.speech?.cleanup = .failed(description: "llama load failed at /Users/someone/Models")
        let text = DiagnosticsInputs.reportText(inputs)
        #expect(text.contains("cleanup=failed\n"))
        #expect(!text.contains("llama load failed"))
        #expect(!text.contains("/Users/"))
        #expect(!text.contains("Built-in Microphone"))
        inputs.speech?.cleanup = .ready
        #expect(DiagnosticsInputs.reportText(inputs).contains("cleanup=ready\n"))
    }

    /// A verified S1-mini the service could not load reads as a problem, matching the Settings row that sends the
    /// user here (add-dictation-cleanup D10).
    @Test func aCleanupModelThatCouldNotStartIsNotReady() {
        var inputs = Self.inputs
        inputs.readiness[ModelRegistry.s1MiniQ4KM.id] = .ready(URL(filePath: "/tmp/Models"))
        let row = { (inputs: DiagnosticsInputs) in
            DiagnosticsInputs.makeState(inputs).sections.flatMap(\.rows).first { $0.id == "model.s1-mini-q4km" }
        }
        inputs.speech?.cleanup = .failed(description: "load")
        #expect(row(inputs)?.status == .problem)
        #expect(row(inputs)?.words == "Couldn't start")
        #expect(row(inputs)?.consequence == "Dictation uses rules.")
        #expect(row(inputs)?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .quitAndReopen)
        inputs.speech?.cleanup = .loading
        #expect(row(inputs)?.status == .pending)
        #expect(row(inputs)?.words == "Starting")
        inputs.speech?.cleanup = .ready
        #expect(row(inputs)?.status == .ready)
        #expect(row(inputs)?.words == "Ready")
        inputs.speech = nil
        #expect(row(inputs)?.words == "Ready")
    }

    @Test func stateHasFourSectionsAndOneFixPerRow() {
        let state = DiagnosticsInputs.makeState(Self.inputs)
        #expect(state.sections.map(\.title) == ["Permissions", "Keyboard", "Models and speech", "System"])
        let rows = state.sections.flatMap(\.rows)
        let typing = rows.first { $0.id == "typing" }
        #expect(typing?.words == "Clipboard only · Accessibility")
        #expect(typing?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .open(.typing))
        #expect(typing?.fix?.title == "Open Accessibility Settings")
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

    @Test func chosenAppsAreReadyAndOfferAnotherApp() {
        let system = OnboardingModelTests.FakeSystem()
        let monitor = HealthMonitor(
            probes: system.probes,
            facts: SystemFacts(
                osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0),
                signature: .certificate))
        var inputs = Self.inputs
        inputs.report = monitor.report
        #expect(inputs.report.scope == .notGranted)
        #expect(!DiagnosticsWindowController.isGranted(.typing, inputs.report))
        #expect(DiagnosticsInputs.needsRelaunchCheck(.typing, inputs.report))

        system.trusted = true
        system.allApps = false
        monitor.refresh()
        inputs.report = monitor.report
        inputs.stale = [.typing]
        let chosen = Self.row("typing", inputs)
        #expect(inputs.report.scope == .chosenAppsOnly)
        #expect(chosen?.status == .ready)
        #expect(chosen?.words == "Chosen apps only · System & App Protection Override")
        #expect(
            chosen?.consequence
                == "Halo types into chosen apps. In other apps, Halo copies your words for you to paste.")
        #expect(chosen?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .open(.typing))
        #expect(chosen?.fix?.title == "Choose an App…")
        #expect(DiagnosticsWindowController.isGranted(.typing, inputs.report))
        #expect(!DiagnosticsInputs.needsRelaunchCheck(.typing, inputs.report))

        system.allApps = true
        monitor.refresh()
        inputs.report = monitor.report
        let full = Self.row("typing", inputs)
        #expect(full?.status == .ready)
        #expect(full?.fix == nil)
        #expect(DiagnosticsWindowController.isGranted(.typing, inputs.report))
        #expect(!DiagnosticsInputs.needsRelaunchCheck(.typing, inputs.report))
    }

    /// A speech model that could not start, with or without a fallback, always has a way out.
    @Test func speechThatCouldNotStartOffersQuitAndReopen() {
        var inputs = Self.inputs
        inputs.speech?.engines[.ultra] = .failed(description: "load")
        #expect(Self.row("speech", inputs)?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .quitAndReopen)
        inputs.speech?.engines[.ultra] = .loading
        #expect(Self.row("speech", inputs)?.fix == nil)
    }

    static func row(_ id: String, _ inputs: DiagnosticsInputs) -> DiagnosticsViewState.Row? {
        DiagnosticsInputs.makeState(inputs).sections.flatMap(\.rows).first { $0.id == id }
    }

    /// The speech row names the engine dictation really uses (add-model-self-test D9).
    @Test func speechRowFollowsTheRoute() {
        var inputs = Self.inputs
        func row(_ engines: [SpeechEngineID: SpeechEngineState], _ checks: [SpeechEngineID: SpeechEngineCheck])
            -> DiagnosticsViewState.Row?
        {
            let status = SpeechServiceStatus(engines: engines, appleLanguages: [.en])
            inputs.speech = status
            inputs.route = SpeechRoute(language: .en, choice: nil, status: status, checks: checks)
            return Self.row("speech", inputs)
        }
        let ready: [SpeechEngineID: SpeechEngineState] = [.ultra: .ready, .parakeetV2: .ready]
        #expect(row(ready, [.ultra: .passed, .parakeetV2: .passed])?.status == .ready)
        let failed = row(ready, [.ultra: .failed(.transcriptMismatch), .parakeetV2: .passed])
        #expect(failed?.status == .attention)
        #expect(failed?.words == "Parakeet Ultra didn't pass its check on this Mac.")
        #expect(failed?.consequence == "Dictation uses Parakeet TDT v2 until it does.")
        let loading = row(
            [.ultra: .loading, .parakeetV2: .ready],
            [.ultra: .passed, .parakeetV2: .failed(.transcriptMismatch), .appleSpeech: .passed])
        #expect(loading?.consequence == "Dictation uses Apple Speech until Parakeet Ultra is ready.")
    }

    /// Secure Input names its holder and the configured key, and never says typing is paused (add-dictation D13).
    @Test func secureInputNamesTheHolderAndTheKey() {
        var inputs = Self.inputs
        inputs.report.secureInput = true
        inputs.report.secureInputApp = "1Password"
        let fn = Self.row("secureInput", inputs)
        #expect(fn?.words == "On")
        #expect(
            fn?.consequence
                == "1Password has secure input on. Holding Fn still works; Halo won't type into password fields.")
        inputs.key = .rightCommand
        #expect(
            Self.row("secureInput", inputs)?.consequence
                == "1Password has secure input on. Holding Right Command still works; Halo won't type into password fields."
        )
    }

    /// The attention snapshot shows Secure Input on with its holder, so the review reads it (add-dictation D17).
    @Test func attentionFixtureShowsTheSecureInputHolder() {
        let row = Self.row("secureInput", OnboardingFixtures.diagnosticsAttention)
        #expect(row?.words == "On")
        #expect(row?.consequence?.hasPrefix("1Password has secure input on.") == true)
    }

    @Test func secureInputWithAnUnknownHolder() {
        var inputs = Self.inputs
        inputs.report.secureInput = true
        inputs.report.secureInputApp = nil
        let consequence = Self.row("secureInput", inputs)?.consequence ?? ""
        #expect(consequence.hasPrefix("An app has secure input on."))
        #expect(!consequence.contains("paused"))
        inputs.report.secureInput = false
        #expect(Self.row("secureInput", inputs)?.words == "Off")
    }

    /// The Fn key listening row adds the listener's own state (add-dictation D13).
    @Test func hotkeyRowShowsTheListener() {
        var inputs = Self.inputs
        inputs.report.inputMonitoring = true
        inputs.report.hotkeyReady = true
        inputs.listener = .listening
        #expect(Self.row("hotkey", inputs)?.words == "Ready · Input Monitoring · Listening")
        inputs.listener = .off
        #expect(Self.row("hotkey", inputs)?.words == "Allowed · Input Monitoring · Not listening")
        #expect(Self.row("hotkey", inputs)?.status == .pending, "no green check while nothing listens")
        inputs.listener = .failed
        let failed = Self.row("hotkey", inputs)
        #expect(failed?.status == .problem)
        #expect(failed?.consequence == "Halo couldn't start its key listener.")
        #expect(failed?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .quitAndReopen)
    }

    /// Copy Report carries the listener's state, so a refused tap the window shows as a problem is in the report
    /// too, not hidden behind `hotkey=ready` (QA DIAG-8).
    @Test func reportNamesTheListenerState() {
        var inputs = Self.inputs
        inputs.report.hotkeyReady = true
        inputs.listener = .failed
        let text = DiagnosticsInputs.reportText(inputs)
        #expect(text.contains("hotkey=ready\n"))
        #expect(text.contains("listener=failed\n"))
        inputs.listener = .listening
        #expect(DiagnosticsInputs.reportText(inputs).contains("listener=listening\n"))
        inputs.listener = .off
        #expect(DiagnosticsInputs.reportText(inputs).contains("listener=off\n"))
    }

    /// Copy Report confirms: the button reads "Copied", then "Copy Report" again (QA DIAG-9). A private pasteboard
    /// keeps the user's clipboard untouched.
    @Test func copyReportConfirms() async throws {
        let monitor = HealthMonitor(
            probes: OnboardingModelTests.FakeSystem().probes,
            facts: SystemFacts(
                osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0),
                signature: .certificate))
        let diagnostics = DiagnosticsWindowController(monitor: monitor, coordinator: nil, speech: nil, dictation: nil)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo.diagnostics.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        #expect(!diagnostics.reportCopied)
        diagnostics.copyReport(to: pasteboard)
        #expect(pasteboard.string(forType: .string)?.hasPrefix("Halo Diagnostics") == true)
        #expect(diagnostics.reportCopied)
        var inputs = Self.inputs
        inputs.copied = true
        #expect(DiagnosticsInputs.makeState(inputs).copyReportTitle == "Copied")
        let deadline = ContinuousClock.now + DiagnosticsViewState.copiedDuration + waitLimit(.seconds(3))
        while diagnostics.reportCopied && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!diagnostics.reportCopied)
    }

    /// The hotkey row and its consequence name the key Halo tells the user to press, and the Globe key needs
    /// attention only while that key is Fn (add-onboarding-shortcuts D19).
    @Test func hotkeyAndGlobeRowsFollowTheKey() {
        var inputs = Self.inputs
        inputs.report.hotkeyReady = false
        inputs.report.globe = .emojiAndSymbols
        // Fn: unchanged.
        #expect(Self.row("hotkey", inputs)?.name == "Fn key listening")
        #expect(Self.row("hotkey", inputs)?.consequence == "Holding Fn in other apps won't start dictation.")
        #expect(Self.row("globe", inputs)?.status == .attention)
        #expect(Self.row("globe", inputs)?.words == "Show Emoji & Symbols")
        // The store edition does not read it, so there is nothing to fix.
        inputs.report.globe = .notRead
        #expect(Self.row("globe", inputs)?.status == .info)
        #expect(Self.row("globe", inputs)?.words == "Not checked")
        #expect(Self.row("globe", inputs)?.fix == nil)
        inputs.report.globe = .emojiAndSymbols
        // Control and Option.
        inputs.key = .controlOption
        #expect(Self.row("hotkey", inputs)?.name == "Control and Option keys listening")
        #expect(
            Self.row("hotkey", inputs)?.consequence
                == "Holding Control and Option in other apps won't start dictation.")
        let globe = Self.row("globe", inputs)
        #expect(globe?.status == .ready)
        #expect(globe?.words == "Show Emoji & Symbols · Not used by Halo")
        #expect(globe?.fix == nil)
        // Right Option.
        inputs.key = .rightOption
        #expect(Self.row("hotkey", inputs)?.name == "Right Option key listening")
        #expect(Self.row("hotkey", inputs)?.consequence == "Holding Right Option in other apps won't start dictation.")
        #expect(Self.row("globe", inputs)?.status == .ready)
        inputs.report.hotkeyReady = true
        #expect(Self.row("hotkey", inputs)?.name == "Right Option key listening")
    }

    @Test func aReservedShortcutPreservesListenerAndPermissionFacts() {
        var inputs = Self.inputs
        inputs.key = nil
        inputs.report.hotkeyReady = true
        inputs.report.inputMonitoring = true
        inputs.listener = .listening
        inputs.report.secureInput = true
        inputs.report.secureInputApp = "1Password"

        let listening = Self.row("hotkey", inputs)
        #expect(listening?.name == "Dictation shortcut listener")
        #expect(listening?.words == "Ready · Input Monitoring · Listening")
        #expect(listening?.status == .attention)
        #expect(listening?.consequence?.contains("VoiceOver uses Control and Option") == true)
        #expect(listening?.fix == nil)
        #expect(DiagnosticsInputs.reportText(inputs).contains("hotkey=ready"))
        #expect(
            Self.row("secureInput", inputs)?.consequence
                == "1Password has secure input on. Halo won't type into password fields.")

        inputs.listener = .off
        #expect(Self.row("hotkey", inputs)?.words == "Allowed · Input Monitoring · Not listening")
        inputs.listener = .failed
        let failed = Self.row("hotkey", inputs)
        #expect(failed?.status == .problem)
        #expect(failed?.consequence?.hasPrefix("Halo couldn't start its key listener.") == true)
        #expect(failed?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .quitAndReopen)
        inputs.report.hotkeyReady = false
        inputs.report.inputMonitoring = false
        let off = Self.row("hotkey", inputs)
        #expect(off?.words == "Off")
        #expect(off?.fix.flatMap { DiagnosticsFix(id: $0.id) } == .open(.inputMonitoring))
        #expect(DiagnosticsInputs.reportText(inputs).contains("hotkey=off"))
    }

    @Test func fixIdsRoundTrip() {
        for fix in [
            DiagnosticsFix.requestMicrophone, .quitAndReopen, .open(.inputMonitoring), .install("s1-mini-q4km"),
        ] {
            #expect(DiagnosticsFix(id: fix.id) == fix)
        }
    }
}
