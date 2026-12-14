/// Whether the Microphone step's level is too quiet, right or too loud (onboarding-live-mark D6).
public enum MicrophoneLevelVerdict: Sendable, Equatable {
    case tooQuiet, good, tooLoud
}

/// The level verdict beside `MicrophoneCheck`, sharing its thresholds so the two never disagree
/// (onboarding-live-mark D6). The verdict is the band of the highest level above the speech gate
/// within the last second: below `MicrophoneCheck.heardLevel` too quiet, up to `loudAbove` good,
/// above it too loud. Levels at or below the gate change no existing verdict. Before any level above
/// the gate, a level above `MicrophoneCheck.soundLevel` that has been present for 3 s gives too quiet.
/// Non-finite levels are silence.
public struct MicrophoneLevelTracker: Sendable {
    static let gate = -50.0
    static let loudAbove = -12.0
    static let window = Duration.seconds(1)
    static let quietMicrophoneAfter = Duration.seconds(3)
    static let quietBelow = MicrophoneCheck.heardLevel

    private struct Sample: Sendable {
        let at: ContinuousClock.Instant
        let level: Double
    }

    private var speech: [Sample] = []
    private var soundSince: ContinuousClock.Instant?
    private var lastSound: ContinuousClock.Instant?
    private var verdict: MicrophoneLevelVerdict?

    public init() {}

    public mutating func update(level: Double, at now: ContinuousClock.Instant) -> MicrophoneLevelVerdict? {
        let level = level.isFinite ? level : -.infinity
        speech.removeAll { now - $0.at > Self.window }
        if level > Self.gate {
            speech.append(Sample(at: now, level: level))
            let peak = speech.reduce(level) { max($0, $1.level) }
            verdict = Self.band(peak)
        } else if verdict == nil {
            if let lastSound, now - lastSound > Self.window { soundSince = nil }
            if level > MicrophoneCheck.soundLevel {
                soundSince = soundSince ?? now
                lastSound = now
            }
            if let soundSince, let lastSound, now - soundSince >= Self.quietMicrophoneAfter,
                now - lastSound <= Self.window
            {
                verdict = .tooQuiet
            }
        }
        return verdict
    }

    public mutating func reset() {
        self = MicrophoneLevelTracker()
    }

    private static func band(_ peak: Double) -> MicrophoneLevelVerdict {
        if peak < quietBelow { return .tooQuiet }
        return peak > loudAbove ? .tooLoud : .good
    }
}
