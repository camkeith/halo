/// The two tracks of a meeting (add-meeting-capture D1, D4): Me is the microphone, Others is the system audio tap.
/// The tracks are never mixed before transcription.
public enum MeetingTrack: String, Codable, Sendable, Equatable, CaseIterable {
    case me
    case others
}

/// Which pass wrote a meeting segment: live captions while recording, or the post-meeting final pass that replaces
/// them (add-meeting-capture D6, D9, D11).
public enum TranscriptPass: String, Codable, Sendable, Equatable, CaseIterable {
    case live
    case final
}

/// The taint of a meeting segment (add-meeting-capture D6): first-party only for the Me track on headphones,
/// mixed otherwise, because speakers can bleed other voices into the microphone.
public enum SegmentTaint: String, Codable, Sendable, Equatable, CaseIterable {
    case firstParty = "first-party"
    case mixed
}
