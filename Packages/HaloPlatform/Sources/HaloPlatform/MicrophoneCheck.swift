/// Proof that the microphone hears the user (design.md D10): `heard` once the level stays above -40 dBFS for
/// 300 ms, `noSound` after 5 s without any level above -60 dBFS. `heard` holds once reached.
public struct MicrophoneCheck: Sendable {
    public enum Result: Sendable, Equatable {
        case listening, heard, noSound
    }

    static let heardLevel = -40.0
    static let heardDuration = Duration.milliseconds(300)
    static let soundLevel = -60.0
    static let silenceDuration = Duration.seconds(5)

    private var started: ContinuousClock.Instant?
    private var loudSince: ContinuousClock.Instant?
    private var lastSound: ContinuousClock.Instant?
    private var heard = false

    public init() {}

    public mutating func update(level: Double, at now: ContinuousClock.Instant) -> Result {
        if heard { return .heard }
        let started = self.started ?? now
        self.started = started
        if level > Self.heardLevel {
            let loudSince = self.loudSince ?? now
            self.loudSince = loudSince
            if now - loudSince >= Self.heardDuration {
                heard = true
                return .heard
            }
        } else {
            loudSince = nil
        }
        if level > Self.soundLevel { lastSound = now }
        return now - (lastSound ?? started) >= Self.silenceDuration ? .noSound : .listening
    }
}
