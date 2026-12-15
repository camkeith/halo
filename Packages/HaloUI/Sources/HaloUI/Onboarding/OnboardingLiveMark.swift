import Foundation

/// The onboarding plate's live mark (onboarding-live-mark D4, D11): which bar state the plate shows for a step, how
/// it steps through the bar's reducer, and what VoiceOver reads for it.
public enum OnboardingLiveMark {
    /// The bar input the plate shows, or nil for the glossy still (D4). A step this does not know is the glossy still.
    public static func input(for state: OnboardingViewState) -> FloatingBarInput.Kind? {
        switch state.currentStep {
        case .microphone:
            return state.showsMicrophoneMeter ? .listening(labeled: false) : nil
        case .tryIt:
            switch state.tryPhase {
            case .listening: return .listening(labeled: false)
            case .writing: return .finalizing
            case .result: return .inserted
            // A failed attempt is the still ink-3 ribbon: a notice card draws no gold (D4).
            case .message: return .notice(NoticeCatalog.d11())
            case .ready, .waitingForModel, .microphoneNeeded, .noInputDevice: return nil
            }
        default:
            return nil
        }
    }

    /// Steps `model` through `FloatingBarReducer.step`, as the bar's controller does. A finalizing input asks for one
    /// re-step after the writing delay, which turns the held fill into the writing streak.
    public static func step(
        _ model: FloatingBarModel, input: FloatingBarInput.Kind, reduceMotion: Bool, at date: Date
    ) -> (model: FloatingBarModel, recheckAfter: Duration?) {
        // The live view reads the level on its display link, so the model's level is the stopped marker.
        let next = FloatingBarReducer.step(
            model,
            FloatingBarInput(
                kind: input, levelDBFS: FloatingBarMotion.stoppedLevelDBFS, reduceMotion: reduceMotion, at: date))
        return (next, input == .finalizing ? .milliseconds(150) : nil)
    }

    /// The plate mark's VoiceOver value: the state, with the Microphone step's verdict while listening (D11).
    public static func accessibilityValue(_ kind: FloatingBarKind, verdict: LevelVerdict?) -> String? {
        switch kind {
        case .listening:
            guard let verdict else { return "Listening" }
            return "Listening, \(verdict.spoken)"
        case .writing: return "Writing"
        case .ready: return "Done"
        case .paused, .notice, .hidden, .meeting, .meetingNotice: return nil
        }
    }
}

extension OnboardingViewState {
    /// The Microphone step's one status row (D6).
    public struct MicrophoneStatus: Equatable, Sendable {
        public var text: String
        /// The attention or ready glyph; nil for the plain verdict lines.
        public var glyph: HealthStatus?
        /// True for the verdict lines, which the row announces itself; "Heard you" and the no-sound line are
        /// already announced by `announcement`.
        public var announcesItself: Bool
    }

    /// The row in a fixed order, so the column never shows two lines that disagree: no sound, too loud, heard,
    /// too quiet or good, else nil. Nil outside `showsMicrophoneMeter`.
    public var microphoneStatus: MicrophoneStatus? {
        guard showsMicrophoneMeter else { return nil }
        if microphonePhase == .noSound, let proofLine {
            return MicrophoneStatus(text: proofLine, glyph: .attention, announcesItself: false)
        }
        if levelVerdict == .tooLoud, let levelVerdict {
            return MicrophoneStatus(text: levelVerdict.line, glyph: .attention, announcesItself: true)
        }
        if microphonePhase == .heard, let proofLine {
            return MicrophoneStatus(text: proofLine, glyph: .ready, announcesItself: false)
        }
        guard let levelVerdict else { return nil }
        return MicrophoneStatus(text: levelVerdict.line, glyph: nil, announcesItself: true)
    }
}
