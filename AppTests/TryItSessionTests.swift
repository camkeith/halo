import Carbon.HIToolbox
import CoreGraphics
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// Try it's local test (design.md D10) with a fake capture (1 s of zeros), a fake speech service and a test clock
/// the fake service advances by exactly 50 ms, so the measured latency is exact. No microphone, model or service.
@Suite @MainActor struct TryItSessionTests {
    typealias FakeCapture = OnboardingModelTests.FakeCapture
    typealias FakeSpeech = OnboardingModelTests.FakeSpeech

    @MainActor final class Harness {
        let clock = TestClock()
        let capture = FakeCapture()
        let speech: FakeSpeech
        var conditions = TryItConditions(
            microphone: .granted,
            status: SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: []),
            wait: .loading(engine: "Parakeet Ultra"))
        /// False when the model found no usable input device, so it holds no capture.
        var captureRunning = true
        var voiceOverRunning = false
        let suiteName = "TryItSessionTests.\(UUID().uuidString)"
        let settings: DictationSettings
        let cleanupSettings: CleanupSettings
        private(set) var session: TryItSession!

        /// `cleaner` defaults to one that answers `modelNotReady`, so cleanup takes the rules.
        init(language: DictationLanguage = .en, cleaner: DictationCleaner = .passThrough) {
            speech = FakeSpeech(clock: clock)
            let defaults = UserDefaults(suiteName: suiteName)!
            settings = DictationSettings(defaults: defaults, globe: { .doNothing })
            settings.language = language
            cleanupSettings = CleanupSettings(defaults: defaults)
            let capture = capture
            session = TryItSession(
                capture: { [unowned self] in captureRunning ? capture : nil }, transcriber: speech.transcriber,
                conditions: { [unowned self] in conditions },
                settings: settings,
                cleanup: TryItCleanup(settings: cleanupSettings, cleaner: cleaner, lowPower: { false }),
                clock: clock, voiceOver: { [unowned self] in voiceOverRunning })
        }

        deinit {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
    }

    /// Lets the session's tasks run without moving the test clock.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    @Test func ultraResultHallmarkShowsTheMeasuredLatency() async {
        let harness = Harness()
        harness.session.toggle()
        #expect(await eventually { harness.speech.appended == 10 })
        harness.session.toggle()
        let expected = TryPhase.result(
            text: "Hello from Halo.", hallmark: "on this Mac · Parakeet Ultra · 0.05 s", caption: nil)
        #expect(await eventually { harness.session.phase == expected })
        #expect(harness.speech.finished == 1)
        #expect(harness.session.fastest == 0.05)
    }

    /// One hands-free test with the fake speech service answering `text`.
    private func result(_ harness: Harness, text: String) async -> TryPhase {
        harness.speech.transcript.text = text
        harness.session.toggle()
        _ = await eventually { harness.speech.appended == 10 }
        harness.session.toggle()
        _ = await eventually { if case .result = harness.session.phase { true } else { false } }
        return harness.session.phase
    }

    /// A transcript with fillers goes through the cleaner; the cleaned text shows with the S1-mini hallmark
    /// (add-dictation-cleanup D15).
    @Test func modelCleanupShowsTheCleanedTextAndNamesS1Mini() async {
        let requests = Mutex<[String]>([])
        let cleaner = DictationCleaner { request in
            requests.withLock { $0.append(request.text) }
            return CleanupModelReply(text: "Hello from Halo.", failure: nil, modelMilliseconds: 80)
        }
        let harness = Harness(cleaner: cleaner)
        let phase = await result(harness, text: "um hello from halo")
        #expect(
            phase
                == .result(
                    text: "Hello from Halo.", hallmark: "on this Mac · Parakeet Ultra · S1-mini · 0.05 s",
                    caption: nil, spoken: "um hello from halo"))
        #expect(requests.withLock { $0 } == ["hello from halo"])
    }

    /// A rules outcome (the model not ready) still removes the fillers but keeps the current hallmark. With no caret
    /// context the casing pass leaves the words as the rules give them (D11).
    @Test func rulesCleanupKeepsTheCurrentHallmark() async {
        let harness = Harness()
        let phase = await result(harness, text: "um hello from halo")
        #expect(
            phase
                == .result(
                    text: "hello from halo", hallmark: "on this Mac · Parakeet Ultra · 0.05 s", caption: nil,
                    spoken: "um hello from halo"))
    }

    /// With cleanup off the words show as spoken, under the current hallmark.
    @Test func cleanupOffShowsTheWordsAsSpoken() async {
        let harness = Harness()
        harness.cleanupSettings.enabled = false
        let phase = await result(harness, text: "um hello from halo")
        #expect(
            phase
                == .result(text: "um hello from halo", hallmark: "on this Mac · Parakeet Ultra · 0.05 s", caption: nil))
    }

    /// A filler-only dictation cleans to nothing, which reads as silence.
    @Test func fillerOnlyReadsAsSilence() async {
        let harness = Harness()
        harness.speech.transcript.text = "um uh"
        harness.session.toggle()
        _ = await eventually { harness.speech.appended == 10 }
        harness.session.toggle()
        #expect(await eventually { harness.session.phase == .message(TryPhase.silenceMessage) })
    }

    /// The release finishes the recording through its instant, so the chunk the capture still held when the
    /// recording stopped reaches the speech service (add-capture-hub D7, task 7.3).
    @Test func releaseKeepsTheChunkTheCaptureStillHeld() async {
        let harness = Harness()
        harness.capture.heldChunk = [Float](repeating: 0, count: MicrophoneCapture.chunkSize)
        harness.session.toggle()
        #expect(await eventually { harness.speech.appended == 10 })
        let release = mach_absolute_time()
        harness.session.toggle()
        #expect(await eventually { harness.speech.finished == 1 })
        #expect((harness.capture.finishedThrough ?? 0) >= release)
        #expect(harness.speech.appended == 11)
    }

    /// Each press starts the capture before it records, so a hub client places the recording at the press and
    /// never at the step's earlier start or an earlier attempt (add-capture-hub D6, no pre-roll).
    @Test func eachPressStartsTheCaptureBeforeItRecords() async {
        let harness = Harness()
        harness.session.toggle()
        #expect(harness.capture.startAttempts == 1)
        #expect(harness.capture.recordings == 1)
        harness.session.toggle()
        #expect(await eventually { if case .result = harness.session.phase { true } else { false } })
        harness.session.toggle()
        #expect(harness.capture.startAttempts == 2)
        #expect(harness.capture.recordings == 2)
    }

    @Test func shortKeyHoldIsNotSent() async {
        let harness = Harness()
        harness.session.keyDown()
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: false))
        harness.clock.advance(by: .milliseconds(150))
        harness.session.keyUp()
        #expect(harness.session.phase == .message("Hold the key while you speak."))
        await settle()
        #expect(harness.speech.finished == 0)
    }

    @Test func longKeyHoldIsSent() async {
        let harness = Harness()
        harness.session.keyDown()
        harness.clock.advance(by: .milliseconds(300))
        harness.session.keyUp()
        #expect(harness.session.phase == .writing)
        let finished = await eventually { harness.speech.finished == 1 }
        #expect(
            finished,
            "phase=\(harness.session.phase), begins=\(harness.speech.requests.count), chunks=\(harness.speech.appended), finishes=\(harness.speech.finished)"
        )
    }

    @Test(.timeLimit(.minutes(1))) func longKeyHoldReleasedWhileSpeechBeginsSendsBufferedAudio() async throws {
        let harness = Harness()
        let began = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        harness.speech.waitToBegin = {
            began.continuation.yield(())
            var release = gate.stream.makeAsyncIterator()
            _ = await release.next()
        }
        defer { gate.continuation.finish() }
        let finished = AsyncStream<Void>.makeStream()
        harness.speech.onFinish = { finished.continuation.yield(()) }

        harness.session.keyDown()
        var start = began.stream.makeAsyncIterator()
        try #require(await start.next() != nil)
        harness.clock.advance(by: .milliseconds(300))
        harness.session.keyUp()
        #expect(harness.session.phase == .writing)
        #expect(harness.speech.appended == 0)
        #expect(harness.speech.finished == 0)

        gate.continuation.finish()
        var completion = finished.stream.makeAsyncIterator()
        let observed: Void? = await completion.next()
        #expect(observed != nil)
        #expect(harness.speech.appended == 10)
        #expect(harness.speech.finished == 1)
    }

    // MARK: The stored key (add-onboarding-shortcuts D14)

    /// A modifier change in the onboarding window, as the key monitor reads it.
    private func flags(_ keyCode: Int, _ flags: CGEventFlags, _ harness: Harness) {
        let read = PracticeKeyReader(
            type: .flagsChanged, keyCode: UInt16(keyCode), flags: flags.rawValue, carbonModifiers: 0)
        #expect(read.map(harness.session.handleKey) == false)
    }

    private static let rightOptionDown = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)

    @Test func rightOptionStartsAndEndsATestRecording() async {
        let harness = Harness()
        harness.settings.key = .rightOption
        flags(kVK_RightOption, Self.rightOptionDown, harness)
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: false))
        harness.clock.advance(by: .milliseconds(400))
        flags(kVK_RightOption, [], harness)
        #expect(await eventually { harness.speech.finished == 1 })
    }

    @Test func fnIsIgnoredWithRightOptionStored() {
        let harness = Harness()
        harness.settings.key = .rightOption
        flags(kVK_Function, .maskSecondaryFn, harness)
        #expect(harness.session.phase == .ready)
        // The left Option key never counts either.
        flags(kVK_Option, .maskAlternate, harness)
        #expect(harness.session.phase == .ready)
    }

    @Test func controlAndOptionStoredStartsIt() async {
        let harness = Harness()
        harness.settings.key = .controlOption
        flags(kVK_Control, .maskControl, harness)
        #expect(harness.session.phase == .ready)
        flags(kVK_Option, [.maskControl, .maskAlternate], harness)
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: false))
        harness.clock.advance(by: .milliseconds(400))
        flags(kVK_Option, .maskControl, harness)
        #expect(await eventually { harness.speech.finished == 1 })
    }

    /// ⌘ joining Control and Option within the minimum hold is a menu chord such as ⌃⌥⌘1, so the recording is
    /// cancelled; after the minimum hold it keeps recording (add-notes-live-editing D15).
    @Test func commandJoiningControlAndOptionCancelsWithinTheMinimumHold() async {
        let harness = Harness()
        harness.settings.key = .controlOption
        flags(kVK_Control, .maskControl, harness)
        flags(kVK_Option, [.maskControl, .maskAlternate], harness)
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: false))
        harness.clock.advance(by: .milliseconds(50))
        flags(kVK_Command, [.maskControl, .maskAlternate, .maskCommand], harness)
        #expect(harness.session.phase == .ready)
        flags(kVK_Command, [.maskControl, .maskAlternate], harness)
        flags(kVK_Option, .maskControl, harness)
        #expect(harness.session.phase == .ready)
        #expect(harness.speech.finished == 0)

        flags(kVK_Option, [.maskControl, .maskAlternate], harness)
        harness.clock.advance(by: .milliseconds(400))
        flags(kVK_Command, [.maskControl, .maskAlternate, .maskCommand], harness)
        #expect(harness.session.phase != .ready)
        flags(kVK_Command, [.maskControl, .maskAlternate], harness)
        flags(kVK_Option, .maskControl, harness)
        #expect(await eventually { harness.speech.finished == 1 })
    }

    @Test func voiceOverChangesWithinOneSessionRespectTheCurrentFallbackSetting() async {
        let harness = Harness()
        harness.settings.key = .fn
        harness.settings.controlOption = true
        flags(kVK_Control, .maskControl, harness)
        harness.voiceOverRunning = true
        flags(kVK_Option, [.maskControl, .maskAlternate], harness)
        #expect(harness.session.phase == .ready)
        flags(kVK_Option, .maskControl, harness)
        harness.voiceOverRunning = false
        flags(kVK_Option, [.maskControl, .maskAlternate], harness)
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: false))
        harness.clock.advance(by: .milliseconds(400))
        flags(kVK_Option, .maskControl, harness)
        #expect(await eventually { harness.speech.finished == 1 })
    }

    /// Esc while recording cancels and is consumed; a key read with no recording passes through.
    @Test func escapeCancelsARecording() {
        let harness = Harness()
        flags(kVK_Function, .maskSecondaryFn, harness)
        let escape = PracticeKeyReader(type: .keyDown, keyCode: UInt16(kVK_Escape), flags: 0, carbonModifiers: 0)
        #expect(escape.map(harness.session.handleKey) == true)
        #expect(harness.session.phase == .ready)
        #expect(escape.map(harness.session.handleKey) == false)
    }

    @Test func toggleTwiceTranscribesOnce() async {
        let harness = Harness()
        harness.session.toggle()
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: true))
        harness.session.toggle()
        #expect(await eventually { if case .result = harness.session.phase { true } else { false } })
        #expect(harness.speech.finished == 1)
    }

    @Test func clickOnTheControlRecordsHandsFree() async {
        let harness = Harness()
        harness.session.controlDown()
        harness.clock.advance(by: .milliseconds(100))
        harness.session.controlUp()
        #expect(harness.session.phase == .listening(level: MicrophoneCapture.floor, elapsed: 0, handsFree: true))
        // The next press stops it; its release does nothing.
        harness.session.controlDown()
        harness.session.controlUp()
        #expect(await eventually { harness.speech.finished == 1 })
    }

    /// A recording stops at the 15 s cap and shows its result (D10).
    @Test func recordingStopsAtTheCap() async {
        let harness = Harness()
        harness.session.toggle()
        // The meter and the cap both sleep on the test clock.
        #expect(await eventually { harness.clock.sleepers >= 2 })
        harness.clock.advance(by: .milliseconds(14_990))
        await settle()
        #expect(harness.speech.finished == 0)
        harness.clock.advance(by: .milliseconds(10))
        #expect(await eventually { harness.speech.finished == 1 })
        #expect(await eventually { if case .result = harness.session.phase { true } else { false } })
    }

    /// Key repeats while the control is held (Space repeats) do not restart the recording; the release after
    /// 2 s sends it once.
    @Test func repeatedPressesDoNotRestartTheRecording() async {
        let harness = Harness()
        harness.session.controlDown()
        for _ in 0..<5 { harness.session.controlDown() }
        harness.clock.advance(by: .seconds(2))
        harness.session.controlUp()
        #expect(await eventually { harness.speech.finished == 1 })
        #expect(harness.capture.recordings == 1)
        #expect(harness.speech.requests.count == 1)
    }

    @Test func cancelSendsNothing() async {
        let harness = Harness()
        harness.session.toggle()
        harness.session.cancel()
        #expect(harness.session.phase == .ready)
        await settle()
        #expect(harness.speech.finished == 0)
    }

    @Test func emptyTextShowsTheSilenceLine() async {
        let harness = Harness()
        harness.speech.transcript.text = "  "
        harness.session.toggle()
        harness.session.toggle()
        #expect(
            await eventually {
                harness.session.phase == .message("Halo didn't catch any words. Hold a little longer and speak up.")
            })
    }

    @Test func fallbackEngineAddsTheCaption() async {
        let harness = Harness()
        harness.conditions.status = SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: [.en])
        harness.speech.transcript.engine = .appleSpeech
        harness.session.toggle()
        harness.session.toggle()
        let expected = TryPhase.result(
            text: "Hello from Halo.", hallmark: "on this Mac · Apple Speech · 0.05 s",
            caption: "Parakeet Ultra is still loading, so Apple Speech wrote this. Try again in a moment.")
        #expect(await eventually { harness.session.phase == expected })
    }

    /// The caption says Parakeet Ultra still loads, so it shows only then: never for Ultra's own words, with another
    /// engine chosen or routed to, and never when Ultra is not on this Mac or its download failed.
    @Test(arguments: [
        (routed: SpeechEngineID.parakeetV2, wrote: SpeechEngineID.ultra, ultra: SpeechEngineState.ready),
        (routed: .parakeetV2, wrote: .ultra, ultra: .loading),
        (routed: .ultra, wrote: .ultra, ultra: .loading),
        (routed: .parakeetV2, wrote: .parakeetV2, ultra: .loading),
        (routed: .parakeetV2, wrote: .parakeetV2, ultra: .notInstalled),
        (routed: .appleSpeech, wrote: .appleSpeech, ultra: .notInstalled),
    ])
    func theCaptionShowsOnlyWhileUltraLoads(
        routed: SpeechEngineID, wrote: SpeechEngineID, ultra: SpeechEngineState
    ) async {
        let harness = Harness()
        harness.settings.speechPin = routed
        harness.conditions.status = SpeechServiceStatus(
            engines: [.ultra: ultra, .parakeetV2: .ready], appleLanguages: [.en])
        harness.conditions.engine = routed
        harness.speech.transcript.engine = wrote
        guard case .result(_, _, let caption, _) = await result(harness, text: "Hello from Halo.") else {
            Issue.record("Try it showed no result")
            return
        }
        #expect(caption == nil)
    }

    @Test func microphoneNotGrantedNeedsTheMicrophone() {
        let harness = Harness()
        harness.conditions.microphone = .notDetermined
        #expect(harness.session.phase == .microphoneNeeded(denied: false))
        harness.session.toggle()
        #expect(harness.capture.recordings == 0)
        harness.conditions.microphone = .denied
        #expect(harness.session.phase == .microphoneNeeded(denied: true))
    }

    /// Microphone allowed but no input device: Try it says so instead of an enabled control that does nothing.
    @Test func noInputDeviceBlocksTheControl() {
        let harness = Harness()
        harness.captureRunning = false
        #expect(harness.session.phase == .noInputDevice)
        harness.session.toggle()
        harness.session.controlDown()
        #expect(harness.capture.recordings == 0)
        #expect(harness.session.phase == .noInputDevice)
        harness.captureRunning = true
        #expect(harness.session.phase == .ready)
    }

    @Test func noEngineWhileUltraDownloadsWaits() {
        let harness = Harness()
        harness.conditions.status = SpeechServiceStatus(engines: [.ultra: .notInstalled], appleLanguages: [])
        harness.conditions.wait = WaitReason.from(
            readiness: .downloading(completedBytes: 1, totalBytes: 2), consent: true, engine: "Parakeet Ultra",
            check: nil)
        #expect(harness.session.phase == .waitingForModel(.downloading))
        harness.session.toggle()
        #expect(harness.capture.recordings == 0)
    }

    // MARK: Language and Globe (task 8.3)

    @Test func defaultLanguageFollowsTheSystemLanguage() async {
        #expect(TryItSession.defaultLanguage(for: Locale(identifier: "de_DE")) == .de)
        #expect(TryItSession.defaultLanguage(for: Locale(identifier: "ja_JP")) == .en)
        let harness = Harness(language: TryItSession.defaultLanguage(for: Locale(identifier: "de_DE")))
        harness.session.toggle()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.language == .de)
        harness.session.cancel()
    }

    /// Try it's picker writes the dictation language (add-dictation D12, task 11.3).
    @Test func pickingFrenchStoresFr() {
        let harness = OnboardingModelTests.Harness(step: .tryIt)
        defer { harness.cleanUp() }
        harness.model.actions.setLanguage("fr")
        #expect(harness.model.state.language == "fr")
        #expect(harness.settings.language == .fr)
        #expect(harness.progress.defaults.string(forKey: DictationSettings.Key.language) == "fr")
    }

    /// The session's language is the stored setting, read at each recording.
    @Test func recordingUsesTheStoredLanguage() async {
        let harness = Harness()
        harness.settings.language = .it
        harness.session.toggle()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.language == .it)
        harness.session.cancel()
    }

    @Test func globeLineMatchesTheCopy() {
        let harness = OnboardingModelTests.Harness(
            step: .tryIt,
            configureDictation: { _, settings in
                settings.key = .fn
                settings.controlOption = false
            })
        defer { harness.cleanUp() }
        let tail = " Set it to Do Nothing to use Fn with Halo."
        let cases: [(Int?, String)] = [
            (nil, "Your Globe key may open Emoji or switch input sources." + tail),
            (2, "Your Globe key opens Emoji & Symbols." + tail),
        ]
        for (value, line) in cases {
            harness.system.fnUsage = value
            harness.monitor.refresh()
            let state = OnboardingModel.makeState(harness.model.inputs)
            #expect(state.globeLine == line)
            #expect(state.headline == "Hold Fn and say hello.")
        }
        harness.system.fnUsage = 0
        harness.monitor.refresh()
        let state = OnboardingModel.makeState(harness.model.inputs)
        #expect(state.globeLine == nil)
        #expect(state.headline == "Hold Fn and say hello.")
    }
}
