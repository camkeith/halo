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
        #expect(state.stepIndexLabel == "4 of 6 steps done, Accessibility, Input Monitoring skipped")
    }

    /// The spec's "Skipped steps on Complete" through the real flow: on macOS 26.1 a skipped Accessibility adds
    /// the Input Monitoring step, so Complete counts six steps with Shortcuts and Any app.
    @Test func skippedAccessibilityOnComplete() {
        var inputs = F.completeClipboardOnly
        inputs.skipped = [.typing]
        let state = OnboardingModel.makeState(inputs)
        #expect(state.numberedSteps == [.microphone, .typing, .hotkey, .tryIt, .shortcuts, .anywhere])
        #expect(state.stepIndexLabel == "5 of 6 steps done, Accessibility skipped")
    }

    @Test func chosenAppsOnlyIsReady() {
        let state = OnboardingModel.makeState(F.typingChosenApps)
        #expect(state.primaryTitle == "Continue")
        #expect(state.secondaryButtons.isEmpty && state.permissionStatus == .ready)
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

    nonisolated static let downloadingLine = "You can skip this step while the download continues."
    nonisolated static let installed = ModelReadiness.ready(URL(filePath: "/Models"))
    nonisolated static let waits: [Wait] = [
        Wait(
            readiness: nil, consent: false, check: nil,
            line: "Download the speech model from Hugging Face to dictate on this Mac, or skip this step."),
        Wait(readiness: nil, consent: true, check: nil, line: WaitReason.queued.line),
        Wait(
            readiness: .downloading(completedBytes: 1, totalBytes: 2), consent: true, check: nil,
            line: downloadingLine),
        Wait(readiness: .verifying, consent: true, check: nil, line: WaitReason.verifying.line),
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

    @Test func reservedVoiceOverChordKeepsRealPermissionRecovery() {
        var inputs = F.anywhereNotNoticed
        inputs.dictationKey = .controlOption
        inputs.voiceOver = true
        let ready = OnboardingModel.makeState(inputs)
        #expect(ready.headline == "VoiceOver uses Control and Option.")
        #expect(ready.primaryButton == .skip)
        #expect(ready.secondaryButtons.isEmpty)
        #expect(ready.permissionName == nil)
        #expect(ready.guideLines.isEmpty)
        #expect(ready.paragraph?.contains("Halo Settings › Dictation") == true)

        inputs.report = F.anywhereHotkeyOff.report
        let blocked = OnboardingModel.makeState(inputs)
        #expect(blocked.anywherePhase == .hotkeyOff)
        #expect(blocked.permissionName == "Input Monitoring")
        #expect(blocked.primaryButton == .openSystemSettings)
        #expect(!blocked.guideLines.isEmpty)
    }

    @Test func hotkeyPermissionRemainsSeparateFromVoiceOverReservation() {
        var inputs = F.hotkeyMacOS273
        inputs.dictationKey = .controlOption
        inputs.voiceOver = true
        let state = OnboardingModel.makeState(inputs)
        #expect(state.headline == "Let Halo notice dictation shortcuts.")
        #expect(state.permissionName == "Input Monitoring")
        #expect(state.primaryButton == .openSystemSettings)
        #expect(state.paragraph?.contains("VoiceOver uses Control and Option") == true)
    }

    @Test func completeReportsReservedChordAndKeepsPreviouslyStoredKeyCaps() throws {
        var inputs = F.complete
        inputs.dictationKey = .controlOption
        inputs.voiceOver = true
        inputs.sheet = F.sheet(key: .controlOption)
        let state = OnboardingModel.makeState(inputs)
        let summary = try #require(state.shortcutsSummary)
        #expect(summary.cells.first?.status == .attention)
        #expect(summary.cells.first?.statusText == "VoiceOver conflict")
        #expect(summary.cells.first?.caps.map(\.label) == ["control", "option"])
        #expect(state.paragraph?.contains("Halo Settings › Dictation") == true)
    }

    @Test func globeKeyboardFixRemainsAvailableWhileVoiceOverOwnsTheChord() throws {
        var inputs = F.shortcutsGlobe
        let regular = try #require(OnboardingModel.makeState(inputs).shortcuts)
        #expect(regular.offersGlobeFix)
        #expect(regular.offersControlOptionFix)
        inputs.shortcuts?.voiceOver = true
        let reserved = try #require(OnboardingModel.makeState(inputs).shortcuts)
        #expect(reserved.offersGlobeFix)
        #expect(!reserved.offersControlOptionFix)
    }

    /// Complete's "Your shortcuts" block replaces the listener's "Fn key" row (add-onboarding-shortcuts D9): the
    /// hold (or tap) cell carries the listener's Ready or Off, and the lock cell follows the key.
    @Test func completeShortcutsBlockFollowsTheKey() throws {
        func summary(_ key: DictationKey, behavior: DictationKeyBehavior = .hold, inputs: OnboardingInputs = F.complete)
            throws -> ShortcutsSummary
        {
            var inputs = inputs
            inputs.sheet = F.sheet(key: key, behavior: behavior)
            let state = OnboardingModel.makeState(inputs)
            #expect(!state.completion.contains { $0.name == "Fn key" })
            let row = try #require(state.completion.first { $0.name == ShortcutsSummary.title })
            #expect(row.kind == .shortcuts(inputs.report.hotkeyReady ? .ready : .info))
            return try #require(state.shortcutsSummary)
        }
        func labels(_ summary: ShortcutsSummary) -> [[String]] { summary.cells.map { $0.caps.map(\.label) } }

        let fn = try summary(.fn)
        #expect(labels(fn) == [["fn"], ["fn", "×2"]])
        #expect(fn.cells.map(\.label) == ["Hold to talk", "Lock hands-free"])
        #expect(fn.cells.first?.status == .ready)
        #expect(fn.cells.first?.statusText == "Ready")
        #expect(labels(try summary(.rightOption)) == [["right option"], ["right option", "×2"]])
        #expect(labels(try summary(.rightCommand)) == [["right command"], ["right command", "×2"]])
        #expect(labels(try summary(.controlOption)) == [["control", "option"], ["control", "option", "×2"]])
        let tap = try summary(.rightCommand, behavior: .tap)
        #expect(tap.cells.map(\.label) == ["Tap to start and stop"])
        // The key listener off, with Input Monitoring skipped: the hold cell reads Off as information.
        let off = try summary(.fn, inputs: F.completeClipboardOnly)
        #expect(off.cells.first?.status == .info)
        #expect(off.cells.first?.statusText == "Off")
        #expect(off.cells.last?.status == nil)
    }

    /// The Shortcuts step's state comes from the sheet and the step's live values (add-onboarding-shortcuts D3, D7).
    @Test func shortcutsStepState() throws {
        var inputs = F.inputs(.shortcuts, F.report(microphone: .granted, trusted: true, fnUsage: 2), ledger: F.ready)
        inputs.dictationKey = .controlOption
        inputs.sheet = F.sheet(key: .controlOption)
        inputs.shortcuts = ShortcutsInputs(
            selectedKey: .fn, keysDown: [.fn], practiced: ["hold"],
            conflicts: [.copyLastTranscript: .otherApp, .pasteLastTranscript: .system], recording: .pauseDictation)
        let state = OnboardingModel.makeState(inputs)
        let step = try #require(state.shortcuts)
        #expect(step.selectedKey == .fn)
        #expect(step.instructedKey == .controlOption)
        #expect(step.keysDown == [.fn])
        #expect(step.chordConflicts == ["copyLastTranscript": .otherApp, "pasteLastTranscript": .system])
        #expect(step.recording == "pauseDictation")
        #expect(step.keyConflict == .globe(.emojiAndSymbols))
        #expect(!step.globeGuideLines.isEmpty)
        #expect(step.rows.first { $0.id == "hold" }?.practiced == true)
        #expect(state.headline == "Your shortcuts.")
        #expect(state.primaryTitle == "Continue")
        // Off the step there is no step state.
        #expect(OnboardingModel.makeState(F.complete).shortcuts == nil)
    }

    @Test func globeAdviceKeepsInstructedFnInTheHeadline() {
        let state = OnboardingModel.makeState(F.tryGlobeAdvice)
        #expect(state.headline == "Hold Fn and say hello.")
        #expect(state.inlineButton == .openKeyboardSettings)
        #expect(OnboardingModel.makeState(F.tryReady).headline == "Hold Fn and say hello.")
    }
}
