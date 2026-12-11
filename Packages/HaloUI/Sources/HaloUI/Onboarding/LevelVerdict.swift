/// The Microphone step's level verdict (onboarding-live-mark D6). The app maps `HaloPlatform`'s
/// `MicrophoneLevelVerdict` to it one to one.
public enum LevelVerdict: Sendable, Equatable {
    case tooQuiet, good, tooLoud

    /// The status row's line: the verdict first, then what to do.
    public var line: String {
        switch self {
        case .tooQuiet: "Too quiet. Move closer or speak up."
        case .good: "Sounds good."
        case .tooLoud: "Too loud. Move back a little."
        }
    }

    /// The words VoiceOver appends to the plate mark's "Listening" value.
    public var spoken: String {
        switch self {
        case .tooQuiet: "too quiet"
        case .good: "sounds good"
        case .tooLoud: "too loud"
        }
    }
}
