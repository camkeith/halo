import Foundation
import Testing

@testable import HaloUI

@Suite struct OnboardingLiveMarkTests {
    private func state(
        _ step: OnboardingStep, _ build: (inout OnboardingViewState) -> Void = { _ in }
    ) -> OnboardingViewState {
        var state = OnboardingViewState(
            currentStep: step, numberedSteps: [.microphone, .typing, .tryIt], typingListName: "Accessibility",
            appName: "Halo")
        build(&state)
        return state
    }

    private func microphone(
        _ phase: MicrophonePhase, verdict: LevelVerdict? = nil, permission: PermissionPhase = .granted
    ) -> OnboardingViewState {
        state(.microphone) {
            $0.permission = permission
            $0.microphonePhase = phase
            $0.deviceName = "Built-in Microphone"
            $0.levelVerdict = verdict
        }
    }

    private func tryIt(_ phase: TryPhase) -> OnboardingViewState {
        state(.tryIt) { $0.tryPhase = phase }
    }

    /// Every row of the D4 table.
    @Test func inputTable() {
        let listening = FloatingBarInput.Kind.listening(labeled: false)
        let cases: [(OnboardingViewState, FloatingBarInput.Kind?, String)] = [
            (microphone(.listening), listening, "microphone listening"),
            (microphone(.heard), listening, "microphone heard"),
            (microphone(.noSound), listening, "microphone no sound"),
            (microphone(.noDevice), nil, "microphone no device"),
            (microphone(.listening, permission: .notRequested), nil, "microphone before the grant"),
            (microphone(.listening, permission: .denied), nil, "microphone denied"),
            (tryIt(.listening(level: -20, elapsed: 1, handsFree: false)), listening, "try listening"),
            (tryIt(.writing), .finalizing, "try writing"),
            (tryIt(.result(text: "Hello", hallmark: "h", caption: nil)), .inserted, "try result"),
            (tryIt(.message(TryPhase.tooShortMessage)), .failed(.transcriptionFailed), "try message"),
            (tryIt(.ready), nil, "try ready"),
            (tryIt(.waitingForModel(.loading(engine: "Parakeet Ultra"))), nil, "try waiting"),
            (tryIt(.microphoneNeeded(denied: false)), nil, "try microphone needed"),
            (tryIt(.noInputDevice), nil, "try no device"),
            (state(.welcome), nil, "welcome"),
            (state(.typing), nil, "typing"),
            (state(.hotkey), nil, "hotkey"),
            (state(.anywhere), nil, "any app"),
            (state(.complete), nil, "complete"),
        ]
        for (state, expected, name) in cases {
            #expect(OnboardingLiveMark.input(for: state) == expected, "\(name)")
        }
    }

    /// The plate steps through the bar's reducer: listening, the 150 ms hold, writing, ready, the failed still.
    @Test func stepFollowsTheBar() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let listeningInput = try #require(
            OnboardingLiveMark.input(for: tryIt(.listening(level: -20, elapsed: 0, handsFree: false))))
        let listening = OnboardingLiveMark.step(.hidden, input: listeningInput, reduceMotion: false, at: start)
        #expect(listening.model.kind == .listening(labeled: false))
        #expect(listening.recheckAfter == nil)

        let writingInput = try #require(OnboardingLiveMark.input(for: tryIt(.writing)))
        let holding = OnboardingLiveMark.step(
            listening.model, input: writingInput, reduceMotion: false, at: start.addingTimeInterval(1))
        #expect(holding.model.kind == .listening(labeled: false))
        #expect(holding.model.finalizingSince == start.addingTimeInterval(1))
        #expect(holding.recheckAfter == .milliseconds(150))

        let writing = OnboardingLiveMark.step(
            holding.model, input: writingInput, reduceMotion: false, at: start.addingTimeInterval(1.15))
        #expect(writing.model.kind == .writing(labeled: false))
        #expect(writing.model.showStreak)

        let resultInput = try #require(
            OnboardingLiveMark.input(for: tryIt(.result(text: "Hello", hallmark: "h", caption: nil))))
        let ready = OnboardingLiveMark.step(
            writing.model, input: resultInput, reduceMotion: false, at: start.addingTimeInterval(2))
        #expect(ready.model.kind == .ready(labeled: false))
        #expect(ready.model.fill == 0.5)
        #expect(ready.recheckAfter == nil)

        let messageInput = try #require(OnboardingLiveMark.input(for: tryIt(.message(TryPhase.silenceMessage))))
        let failed = OnboardingLiveMark.step(
            ready.model, input: messageInput, reduceMotion: false, at: start.addingTimeInterval(3))
        #expect(failed.model.kind == .notice(.transcriptionFailed))
        #expect(!failed.model.showStreak)
    }

    /// One row, in the D6 order, so the column never shows two lines that disagree.
    @Test func microphoneStatusIsCoherent() {
        let noSound = microphone(.noSound, verdict: .tooQuiet).microphoneStatus
        #expect(noSound?.text == "No sound from Built-in Microphone. Check that it isn't muted.")
        #expect(noSound?.glyph == .attention)
        #expect(noSound?.announcesItself == false)

        let heardLoud = microphone(.heard, verdict: .tooLoud).microphoneStatus
        #expect(heardLoud?.text == "Too loud. Move back a little.")
        #expect(heardLoud?.glyph == .attention)
        #expect(heardLoud?.announcesItself == true)
        // VoiceOver never hears "Heard you" while the row says Too loud; it hears it once the hold clears.
        #expect(microphone(.heard, verdict: .tooLoud).announcement == microphone(.listening).announcement)
        #expect(microphone(.heard, verdict: .good).announcement == "Heard you")

        let heardGood = microphone(.heard, verdict: .good).microphoneStatus
        #expect(heardGood?.text == "Heard you")
        #expect(heardGood?.glyph == .ready)
        #expect(heardGood?.announcesItself == false)

        let quiet = microphone(.listening, verdict: .tooQuiet).microphoneStatus
        #expect(quiet?.text == "Too quiet. Move closer or speak up.")
        #expect(quiet?.glyph == nil)
        #expect(quiet?.announcesItself == true)

        let good = microphone(.listening, verdict: .good).microphoneStatus
        #expect(good?.text == "Sounds good.")
        #expect(good?.glyph == nil)
        #expect(good?.announcesItself == true)

        #expect(microphone(.listening).microphoneStatus == nil)
        #expect(microphone(.noDevice, verdict: .good).microphoneStatus == nil)
        #expect(microphone(.listening, verdict: .good, permission: .notRequested).microphoneStatus == nil)
        #expect(tryIt(.ready).microphoneStatus == nil)
    }

    @Test func accessibilityValues() {
        let listening = FloatingBarKind.listening(labeled: false)
        #expect(OnboardingLiveMark.accessibilityValue(listening, verdict: nil) == "Listening")
        #expect(OnboardingLiveMark.accessibilityValue(listening, verdict: .tooQuiet) == "Listening, too quiet")
        #expect(OnboardingLiveMark.accessibilityValue(listening, verdict: .good) == "Listening, sounds good")
        #expect(OnboardingLiveMark.accessibilityValue(listening, verdict: .tooLoud) == "Listening, too loud")
        #expect(OnboardingLiveMark.accessibilityValue(.writing(labeled: false), verdict: .good) == "Writing")
        #expect(OnboardingLiveMark.accessibilityValue(.ready(labeled: false), verdict: nil) == "Done")
        #expect(OnboardingLiveMark.accessibilityValue(.notice(.transcriptionFailed), verdict: nil) == nil)
        #expect(OnboardingLiveMark.accessibilityValue(.hidden, verdict: nil) == nil)
    }
}
