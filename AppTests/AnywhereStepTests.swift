import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The Any app step (add-dictation design.md D12, D14) driven by a scripted dictation state and signal sequence:
/// every phase, Halo's own window, the Globe copy, Skip then Continue, not noticed from fake inactive time, the
/// practice note and the guide panel's Any app mode. No key, microphone, pasteboard or service is touched.
@Suite @MainActor struct AnywhereStepTests {
    typealias Harness = OnboardingModelTests.Harness

    nonisolated static let ready = SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [])
    static let notes = FrontmostApp(pid: 501, bundleID: "com.apple.Notes", name: "Notes", bundleURL: nil)
    static let mail = FrontmostApp(pid: 502, bundleID: "com.apple.mail", name: "Mail", bundleURL: nil)
    /// The harness passes 4242 as Halo's own pid.
    static let halo = FrontmostApp(pid: 4242, bundleID: "io.github.camkeith.halo.dev", name: "Halo", bundleURL: nil)

    /// The Any app step with Input Monitoring, the Microphone and an engine for English.
    private func harness(
        osVersion: OperatingSystemVersion = .init(majorVersion: 26, minorVersion: 1, patchVersion: 0),
        configure: (OnboardingModelTests.FakeSystem) -> Void = { _ in }
    ) async -> Harness {
        let harness = Harness(
            step: .anywhere,
            configure: {
                $0.listen = true
                configure($0)
            }, readiness: [OnboardingModelTests.ultraID: OnboardingModelTests.installedModel],
            prepare: { Self.ready }, osVersion: osVersion, passed: [OnboardingModelTests.ultraID])
        _ = await eventually {
            harness.selfTests.speechStatus != nil
                && harness.model.state.anywherePhase != .waitingForModel(.loading(engine: "Parakeet Ultra"))
        }
        return harness
    }

    /// One whole session: key-down, listening, finalizing, then the settled outcome with the state it leaves.
    private func dictate(
        _ harness: Harness, into app: FrontmostApp, outcome: DictationOutcome, state: DictationState,
        milliseconds: Int? = 210, cleanupModel: String? = nil
    ) async {
        let id = UUID()
        let dictation = harness.dictation
        dictation.targetApp = app
        dictation.state = .listening(.pushToTalk, sessionID: id)
        dictation.send(.keyDown(sessionID: id, uptimeNanoseconds: 1))
        guard case .listening(let listeningIn, _) = harness.model.state.anywherePhase else {
            Issue.record("not listening: \(harness.model.state.anywherePhase)")
            return
        }
        #expect(listeningIn == app.name)
        dictation.state = .finalizing(sessionID: id)
        #expect(harness.model.state.anywherePhase == .writing)
        // Until its settled signal arrives, the session still reads as writing, whatever the state shows.
        dictation.state = state
        #expect(await eventually { harness.model.state.anywherePhase == .writing })
        dictation.send(
            .settled(
                sessionID: id, outcome: outcome, endToInsertMilliseconds: milliseconds, engine: .ultra,
                cleanupModel: cleanupModel))
        #expect(await eventually { harness.model.state.anywherePhase != .writing })
        dictation.state = .idle
    }

    // MARK: Phases

    @Test(arguments: [ControlScope.notGranted, .chosenAppsOnly, .full])
    func readyAsksForAnyApp(scope: ControlScope) async {
        let harness = await harness(osVersion: OnboardingModelTests.macOS27Point3) {
            $0.trusted = scope != .notGranted
            $0.allApps = scope == .full
        }
        defer { harness.cleanUp() }
        let state = harness.model.state
        #expect(state.currentStep == .anywhere)
        #expect(state.anywherePhase == .ready)
        #expect(state.headline == "Now try it in any app.")
        let instruction =
            switch scope {
            case .notGranted: "Press ⌘V to paste your words."
            case .chosenAppsOnly: "Halo types in the apps you chose. In other apps, press ⌘V to paste."
            case .full: "Halo types your words there."
            }
        #expect(harness.monitor.report.scope == scope)
        #expect(
            state.paragraph
                == "Click into a text field in another app, like Notes or Mail. Hold Fn, speak, and let go. "
                + instruction)
        #expect(
            state.doesLine
                == "Halo never records your screen.")
        #expect(state.primaryTitle == "Skip")
        #expect(state.secondaryButtons == [.openPracticeNote])
        #expect(state.stepIndexLabel == "Step 6 of 6, Any app")
        // Any app runs global dictation: it is never suspended there.
        #expect(!harness.dictation.isSuspended)
    }

    /// When S1-mini's output was inserted, the hallmark names it (add-dictation-cleanup D15).
    @Test func cleanedByTheModelNamesS1MiniInTheHallmark() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        await dictate(
            harness, into: Self.notes, outcome: .inserted(.verified), state: .inserted(.verified, appName: "Notes"),
            cleanupModel: ModelRegistry.s1MiniQ4KM.id)
        #expect(
            harness.model.state.anywherePhase
                == .typed(app: "Notes", verified: true, hallmark: "on this Mac · Parakeet Ultra · S1-mini · 0.21 s"))
    }

    @Test func typedIntoNotesShowsTheHallmarkThenContinue() async throws {
        let harness = await harness()
        defer { harness.cleanUp() }
        await dictate(
            harness, into: Self.notes, outcome: .inserted(.verified),
            state: .inserted(.verified, appName: "Notes"))
        let state = harness.model.state
        #expect(
            state.anywherePhase
                == .typed(app: "Notes", verified: true, hallmark: "on this Mac · Parakeet Ultra · 0.21 s"))
        #expect(state.headline == "Typed into Notes.")
        #expect(state.paragraph == "Halo waits in the menu bar for your next dictation.")
        #expect(state.caption == nil)
        #expect(state.primaryTitle == "Continue")
        #expect(state.secondaryButtons == [.tryAgain])
        // The controller announces the insertion; the step does not announce it again (D11).
        #expect(state.announcement == nil)

        harness.model.actions.perform(.tryAgain, asPrimary: false)
        #expect(harness.model.state.anywherePhase == .ready)
        #expect(harness.model.state.primaryTitle == "Continue")
        harness.model.actions.perform(.continue, asPrimary: true)
        #expect(harness.model.state.currentStep == .complete)
        let row = try #require(harness.model.state.completion.first { $0.name == "Any app" })
        #expect(row.value == "Tested · 0.21 s")
        #expect(!harness.progress.skipped.contains(.anywhere))
    }

    @Test func continueKeepsTheResultWhenSpeechFailsOnRetry() async throws {
        let harness = Harness(
            step: .anywhere, configure: { $0.listen = true },
            readiness: [OnboardingModelTests.ultraID: OnboardingModelTests.installedModel],
            readStatus: { throw SpeechServiceError.sessionNotFound }, passed: [OnboardingModelTests.ultraID])
        defer { harness.cleanUp() }
        await dictate(
            harness, into: Self.notes, outcome: .inserted(.verified),
            state: .inserted(.verified, appName: "Notes"))
        harness.model.actions.perform(.tryAgain, asPrimary: false)
        try #require(await eventually { harness.model.state.anywherePhase == .waitingForModel(.serviceUnavailable) })
        #expect(harness.model.state.primaryButton == .tryAgain)
        try #require(harness.model.state.secondaryButtons == [.continue])
        harness.model.actions.perform(.continue, asPrimary: false)
        #expect(harness.model.state.currentStep == .complete)
        #expect(harness.model.state.completion.first { $0.name == "Any app" }?.value == "Tested · 0.21 s")
        #expect(!harness.progress.skipped.contains(.anywhere))
    }

    @Test func unverifiedShowsTheCaption() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        await dictate(
            harness, into: Self.notes, outcome: .inserted(.unverified),
            state: .inserted(.unverified, appName: "Notes"))
        #expect(
            harness.model.state.caption
                == "Notes doesn't let Halo read its text back, so check that your words are there.")
    }

    @Test func copiedWithTypingOffOffersAllowTyping() async throws {
        let harness = await harness()
        defer { harness.cleanUp() }
        await dictate(
            harness, into: Self.mail, outcome: .failed(.copiedInstead(.typingOff, appName: "Mail")),
            state: .failed(.copiedInstead(.typingOff, appName: "Mail")))
        let state = harness.model.state
        #expect(state.anywherePhase == .copied(app: "Mail"))
        #expect(state.headline == "Copied for Mail.")
        #expect(
            state.paragraph
                == "Halo put your words on the clipboard. Press ⌘V to paste them.")
        #expect(state.primaryTitle == "Continue")
        #expect(state.secondaryButtons == [.allowTyping])
        harness.model.actions.perform(.allowTyping, asPrimary: false)
        #expect(harness.recorder.prompts == 1)
        #expect(harness.recorder.opened == [.typing])
        harness.model.actions.perform(.continue, asPrimary: true)
        let row = try #require(harness.model.state.completion.first { $0.name == "Any app" })
        #expect(row.value == "Copied, not typed")
    }

    @Test func chooseAppAfterCopyingRequestsOnlyTheNextSelection() async throws {
        let harness = Harness(
            step: .anywhere, configure: { $0.listen = true },
            readiness: [OnboardingModelTests.ultraID: OnboardingModelTests.installedModel],
            prepare: { Self.ready }, osVersion: OnboardingModelTests.macOS27Point3,
            passed: [OnboardingModelTests.ultraID])
        defer { harness.cleanUp() }
        try #require(await eventually { harness.model.state.anywherePhase == .ready })
        await dictate(
            harness, into: Self.mail, outcome: .failed(.copiedInstead(.typingOff, appName: "Mail")),
            state: .failed(.copiedInstead(.typingOff, appName: "Mail")))
        harness.model.actions.perform(.chooseApp, asPrimary: false)
        harness.system.trusted = true
        harness.system.allApps = false
        harness.monitor.refresh()
        try #require(harness.monitor.report.scope == .chosenAppsOnly)
        try #require(harness.model.state.secondaryButtons == [.chooseApp])
        harness.model.actions.perform(.chooseApp, asPrimary: false)
        #expect(harness.recorder.prompts == 2)
        #expect(harness.recorder.opened.isEmpty)
        #expect(harness.recorder.guides.isEmpty)
    }

    @Test func messages() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        let cases: [(DictationOutcome, String)] = [
            (
                .failed(.copiedInstead(.noTextField, appName: "Notes")),
                "Halo didn't find a text field there. Click into one, then hold Fn again. Your words are on the "
                    + "clipboard."
            ),
            (
                .failed(.copiedInstead(.appNotAllowed, appName: "Microsoft Outlook")),
                "Microsoft Outlook isn't one of the apps Halo may type into, so Halo copied your words. Press ⌘V to "
                    + "paste."
            ),
            (
                .failed(.copiedInstead(.couldNotType, appName: "Notes")),
                "Halo couldn't type there, so it copied your words. Press ⌘V to paste."
            ),
            (
                .failed(.notInserted(.secureField, appName: "Safari")),
                "That's a password field, so Halo didn't type your words there or keep them."
            ),
            (
                .failed(.notInserted(.pasteboardRejected, appName: "Notes")),
                "Couldn't write to the clipboard. Use Paste Last Transcript."
            ),
            (.failed(.nothingHeard), "Halo didn't catch any words. Hold a little longer and speak up."),
            (.failed(.transcriptionFailed), "Halo couldn't transcribe that. Try again."),
            (.discarded, "Hold the key while you speak."),
        ]
        for (outcome, text) in cases {
            await dictate(harness, into: Self.notes, outcome: outcome, state: .idle)
            let state = harness.model.state
            #expect(state.paragraph == text, "\(outcome)")
            #expect(state.headline == "Now try it in any app.")
            #expect(state.primaryTitle == "Skip")
            #expect(state.secondaryButtons == [.tryAgain])
            #expect(state.announcement == text)
        }
        await dictate(harness, into: Self.notes, outcome: .cancelled, state: .idle)
        #expect(harness.model.state.anywherePhase == .ready)
    }

    @Test func halosOwnWindow() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        await dictate(
            harness, into: Self.halo, outcome: .failed(.copiedInstead(.noTextField, appName: "Halo")), state: .idle)
        #expect(harness.model.state.anywherePhase == .message(.ownWindow))
        #expect(
            harness.model.state.paragraph
                == "That was Halo's own window. Switch to another app, click into a text field, then hold Fn.")
    }

    @Test(arguments: [false, true]) func globeKeyCopyRespectsTheFallbackChoice(_ fallback: Bool) async {
        let harness = await harness { $0.fnUsage = 2 }
        defer { harness.cleanUp() }
        harness.settings.key = .fn
        harness.settings.controlOption = fallback
        let key = fallback ? "Control and Option" : "Fn"
        let state = harness.model.state
        #expect(
            state.paragraph
                == "Click into a text field in another app, like Notes or Mail. Hold \(key), speak, and let go. "
                + "Press ⌘V to paste your words.")
        let advice = "Your Globe key opens Emoji & Symbols. Set it to Do Nothing to use Fn with Halo."
        #expect(state.globeLine == (fallback ? nil : advice))
        #expect(state.inlineButton == (fallback ? nil : .openKeyboardSettings))
        harness.system.listen = false
        harness.monitor.refresh()
        #expect(harness.model.state.headline == "Let Halo notice the \(key) key\(fallback ? "s" : "").")
    }

    @Test func hotkeyOffAsksForInputMonitoring() async {
        let harness = await harness { $0.listen = false }
        defer { harness.cleanUp() }
        let state = harness.model.state
        #expect(state.anywherePhase == .hotkeyOff)
        #expect(state.headline == "Let Halo notice the Fn key.")
        #expect(state.paragraph == "To start dictation in other apps, Halo needs Input Monitoring.")
        #expect(
            state.doesLine
                == "When you're not dictating, Halo sees only modifier keys like Fn, never the letters you type.")
        #expect(state.primaryTitle == "Open System Settings")
        #expect(state.secondaryButtons == [.skip])
        #expect(state.permissionName == "Input Monitoring")
        #expect(!state.guideLines.isEmpty)
        harness.model.actions.primary()
        #expect(harness.recorder.listenRequests == 1)
        #expect(harness.recorder.opened == [.inputMonitoring])
    }

    @Test func readyServiceStillWaitsForSpeechCheck() async {
        let gate = OnboardingModelTests.SampleGate()
        let harness = Harness(
            step: .anywhere, configure: { $0.listen = true },
            readiness: [OnboardingModelTests.ultraID: OnboardingModelTests.installedModel],
            prepare: { Self.ready }, makeSample: { await gate.make() })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.selfTests.speechStatus == Self.ready })
        #expect(harness.model.state.anywherePhase == .waitingForModel(.loading(engine: "Parakeet Ultra")))
        gate.release()
        #expect(await eventually { harness.model.state.anywherePhase == .ready })
    }

    @Test func microphoneAndModelWaitUseTryItsCopy() async {
        let harness = await harness { $0.microphone = .notDetermined }
        defer { harness.cleanUp() }
        #expect(harness.model.state.anywherePhase == .microphoneNeeded(denied: false))
        #expect(harness.model.state.primaryTitle == "Allow Microphone")
        let waiting = Harness(step: .anywhere, configure: { $0.listen = true })
        defer { waiting.cleanUp() }
        #expect(waiting.model.state.anywherePhase == .waitingForModel(.notDownloaded))
        #expect(waiting.model.state.primaryTitle == "Download Speech Model")
        #expect(waiting.model.state.secondaryButtons == [.skip])
    }

    /// Skip until a dictation typed or copied: Skip stores the skip and Complete reads "Not tried".
    @Test func skipLeavesNotTried() async throws {
        let harness = await harness()
        defer { harness.cleanUp() }
        harness.model.actions.perform(.skip, asPrimary: true)
        #expect(harness.model.state.currentStep == .complete)
        #expect(harness.progress.skipped.contains(.anywhere))
        let row = try #require(harness.model.state.completion.first { $0.name == "Any app" })
        #expect(row.value == "Not tried")
        #expect(row.kind == .status(.info))
    }

    @Test func resumesAtAnywhere() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        #expect(harness.progress.step == .anywhere)
        #expect(harness.model.state.currentStep == .anywhere)
    }

    // MARK: Not noticed (D12)

    @MainActor final class Source {
        var delivery = BackgroundDelivery.unknown
        var date = Date(timeIntervalSinceReferenceDate: 0)
        var ready = true

        var source: AnywhereSource {
            AnywhereSource(
                state: { .idle }, targetApp: { nil }, backgroundDelivery: { self.delivery },
                signals: { AsyncStream { _ in } })
        }

        func step() -> AnywhereStep {
            AnywhereStep(
                source: source, clock: TestClock(), now: { self.date }, ownPID: 1, hotkeyReady: { self.ready })
        }
    }

    @Test func notNoticedAfterFifteenInactiveSeconds() {
        let fake = Source()
        let step = fake.step()
        step.enter(active: false)
        fake.date = Date(timeIntervalSinceReferenceDate: 14)
        step.check()
        #expect(step.phase == .ready)
        fake.date = Date(timeIntervalSinceReferenceDate: 15)
        step.check()
        #expect(step.phase == .notNoticed)
        // A key event from another app brings ready back.
        fake.delivery = .seen
        step.check()
        #expect(step.phase == .ready)
        step.leave()
    }

    @Test func notNoticedCountsOnlyInactiveTime() {
        let fake = Source()
        let step = fake.step()
        step.enter(active: true)
        fake.date = Date(timeIntervalSinceReferenceDate: 100)
        step.check()
        #expect(step.phase == .ready)
        step.activeChanged(false)
        fake.date = Date(timeIntervalSinceReferenceDate: 110)
        step.activeChanged(true)
        fake.date = Date(timeIntervalSinceReferenceDate: 200)
        step.activeChanged(false)
        fake.date = Date(timeIntervalSinceReferenceDate: 204)
        step.check()
        #expect(step.phase == .ready)
        fake.date = Date(timeIntervalSinceReferenceDate: 205)
        step.check()
        #expect(step.phase == .notNoticed)
        step.leave()
    }

    @Test func noNotNoticedAfterADelivery() {
        let fake = Source()
        fake.delivery = .seen
        let step = fake.step()
        step.enter(active: false)
        fake.date = Date(timeIntervalSinceReferenceDate: 60)
        step.check()
        #expect(step.phase == .ready)
        step.leave()
    }

    @Test func notNoticedCopy() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        harness.recorder.active = false
        harness.model.applicationDidResignActive()
        harness.world.date = Date(timeIntervalSinceReferenceDate: 16)
        harness.model.anywhere.check()
        let state = harness.model.state
        #expect(state.anywherePhase == .notNoticed)
        #expect(state.headline == "Halo didn't notice the Fn key.")
        #expect(state.paragraph == "To start dictation in other apps, Halo needs Input Monitoring.")
        #expect(state.primaryTitle == "Open System Settings")
        #expect(state.secondaryButtons == [.skip])
    }

    // MARK: Practice note (D12)

    @Test func practiceNoteIsWrittenOpenedAndDeletedOnSkip() async throws {
        let harness = await harness()
        defer { harness.cleanUp() }
        harness.model.actions.perform(.openPracticeNote, asPrimary: false)
        let url = harness.noteFolder.appending(path: "Practice Note.rtf")
        #expect(harness.world.openedNotes == [url])
        #expect(try String(contentsOf: url, encoding: .utf8) == "{\\rtf1}")
        harness.model.actions.perform(.skip, asPrimary: true)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func practiceNoteIsDeletedOnContinue() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        harness.model.actions.perform(.openPracticeNote, asPrimary: false)
        let url = harness.noteFolder.appending(path: "Practice Note.rtf")
        #expect(FileManager.default.fileExists(atPath: url.path))
        await dictate(
            harness, into: Self.notes, outcome: .inserted(.verified), state: .inserted(.verified, appName: "Notes"))
        harness.model.actions.perform(.continue, asPrimary: true)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func practiceNoteIsDeletedWhenTheWindowCloses() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        harness.model.actions.perform(.openPracticeNote, asPrimary: false)
        let url = harness.noteFolder.appending(path: "Practice Note.rtf")
        harness.model.windowDidClose()
        #expect(FileManager.default.fileExists(atPath: url.path), "minimizing keeps the note")
        harness.model.windowDidShow()
        harness.model.windowWillClose()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: The way back to Halo (D12)

    @Test func panelMirrorsTheStepWhileHaloIsInactive() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        #expect(harness.recorder.panels.isEmpty)
        harness.recorder.active = false
        harness.model.applicationDidResignActive()
        #expect(harness.recorder.panels.last == AnywherePanelContent(line: "Now try it in any app."))

        let id = UUID()
        harness.dictation.targetApp = Self.notes
        harness.dictation.state = .listening(.pushToTalk, sessionID: id)
        harness.dictation.send(.keyDown(sessionID: id, uptimeNanoseconds: 1))
        #expect(
            await eventually {
                harness.recorder.panels.last == AnywherePanelContent(line: "Listening in Notes", listening: true)
            })
        harness.dictation.state = .inserted(.verified, appName: "Notes")
        harness.dictation.send(
            .settled(sessionID: id, outcome: .inserted(.verified), endToInsertMilliseconds: 210, engine: .ultra))
        let typed = AnywherePanelContent(
            line: "Typed into Notes.", hallmark: "on this Mac · Parakeet Ultra · 0.21 s")
        #expect(await eventually { harness.recorder.panels.last == typed })

        let closes = harness.recorder.closes
        harness.recorder.backToHalo?()
        #expect(harness.recorder.activations == 1)
        harness.recorder.active = true
        harness.model.applicationDidBecomeActive()
        #expect(harness.recorder.closes == closes + 1)
        #expect(harness.model.state.primaryTitle == "Continue")
        #expect(harness.model.state.headline == "Typed into Notes.")
    }

    @Test func panelHidesWhenTheStepIsLeft() async {
        let harness = await harness()
        defer { harness.cleanUp() }
        harness.recorder.active = false
        harness.model.applicationDidResignActive()
        #expect(harness.recorder.panels.count == 1)
        let closes = harness.recorder.closes
        harness.model.actions.perform(.skip, asPrimary: true)
        #expect(harness.recorder.closes == closes + 1)
    }
}
