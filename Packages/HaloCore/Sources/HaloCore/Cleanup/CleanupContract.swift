import Foundation

/// The user's cleanup style (add-dictation-cleanup D2). s1's `formal` expands contractions, which is a word change, so
/// Halo does not offer it.
public enum CleanupStyle: String, Codable, CaseIterable, Sendable {
    case standard, casual, veryCasual

    /// The value s1-mini's control line takes for this style.
    public var controlValue: String {
        switch self {
        case .standard: "semi-formal"
        case .casual: "semi-casual"
        case .veryCasual: "casual"
        }
    }
}

/// What the model is told about the output it should produce (s1-mini model card, "The control line").
public struct CleanupControl: Codable, Sendable, Equatable {
    public var style: CleanupStyle
    public var lists: Bool
    public var email: Bool

    public init(style: CleanupStyle, lists: Bool, email: Bool) {
        self.style = style
        self.lists = lists
        self.email = email
    }

    /// `[Styling: <v>] [Structure: prose|lists] [Context: general|email]`.
    public var controlLine: String {
        "[Styling: \(style.controlValue)] [Structure: \(lists ? "lists" : "prose")] [Context: \(email ? "email" : "general")]"
    }
}

/// The app's request to the speech service's model host. The app sends only English, so there is no language.
public struct CleanupModelRequest: Codable, Sendable, Equatable {
    /// The rule-pre-passed transcript.
    public var text: String
    public var control: CleanupControl
    public var deadlineMilliseconds: Int

    public init(text: String, control: CleanupControl, deadlineMilliseconds: Int) {
        self.text = text
        self.control = control
        self.deadlineMilliseconds = deadlineMilliseconds
    }
}

/// Why the model gave no text.
public enum CleanupModelFailure: String, Codable, Sendable {
    case modelNotReady, tooLong, deadline, modelFailed
}

/// The service's reply: exactly one of `text` and `failure` is set.
public struct CleanupModelReply: Codable, Sendable, Equatable {
    public var text: String?
    public var failure: CleanupModelFailure?
    public var modelMilliseconds: Int?

    public init(text: String?, failure: CleanupModelFailure?, modelMilliseconds: Int?) {
        self.text = text
        self.failure = failure
        self.modelMilliseconds = modelMilliseconds
    }
}

/// Which path produced the inserted text.
public enum CleanupRoute: String, Codable, Sendable {
    case model, rules, none
}

/// Why a dictation took its route, or why the model route fell back to rules.
public enum CleanupReason: String, Codable, Sendable {
    case none, off, rulesOnlyApp, lowPower, language, tooLong, modelNotReady, guardTripped, deadline, modelFailed
    case serviceUnavailable
}

/// Which guard check rejected a model output (D4).
public enum CleanupGuardTrip: String, Codable, Sendable {
    case novelWord, lostIdentifier, markdownEscape, lengthRatio, emptyOutput, lostWord, unappliedCorrection
    /// The model dropped a dictionary term the input had (add-personalization D7).
    case glossaryLock
}

/// The pipeline's result, app-side only; never sent over XPC.
public struct CleanupOutcome: Codable, Sendable, Equatable {
    public var text: String
    public var route: CleanupRoute
    public var reason: CleanupReason
    public var trip: CleanupGuardTrip?
    public var modelMilliseconds: Int?
    /// The pipeline's own style finish took a final period, which only Very casual does
    /// (add-writing-styles-and-languages D4). The style finisher that runs after it reports its own, and the app
    /// combines the two, so the next dictation can put the period back.
    public var droppedFinalPeriod: Bool

    public init(
        text: String, route: CleanupRoute, reason: CleanupReason, trip: CleanupGuardTrip?, modelMilliseconds: Int?,
        droppedFinalPeriod: Bool = false
    ) {
        self.text = text
        self.route = route
        self.reason = reason
        self.trip = trip
        self.modelMilliseconds = modelMilliseconds
        self.droppedFinalPeriod = droppedFinalPeriod
    }
}

extension CleanupModelRequest: SpeechJSONMessage {}
extension CleanupModelReply: SpeechJSONMessage {}
