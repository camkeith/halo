import Foundation

/// What a summary looks for. Every template keeps the same rules: each line cites the transcript, and decisions and
/// action items are written the same way. Raw values are stored with each summary and in Settings.
public enum MeetingSummaryTemplate: String, CaseIterable, Sendable {
    case general
    case oneOnOne
    case standup
    case planning
    case customerCall
    case interview

    public var title: String {
        switch self {
        case .general: "General"
        case .oneOnOne: "One on one"
        case .standup: "Stand-up"
        case .planning: "Planning"
        case .customerCall: "Customer call"
        case .interview: "Interview"
        }
    }

    /// Where the topics come from. Added to the prompt; the model leaves out a heading the meeting never touched.
    var guidance: String {
        switch self {
        case .general:
            "Choose the headings from what the meeting was about."
        case .oneOnOne:
            "Prefer these headings when they were talked about: Progress, Concerns, Feedback, Growth."
        case .standup:
            "Prefer these headings when they were talked about: Done, In progress, Blocked."
        case .planning:
            "Prefer these headings when they were talked about: Goals, Scope, Schedule, Risks, Open questions."
        case .customerCall:
            "Prefer these headings when they were talked about: Needs, Current setup, Objections, Budget and timing."
        case .interview:
            "Prefer these headings when they were talked about: Background, Strengths, Concerns, Their questions."
        }
    }
}
