import Foundation
import HaloCore

/// One dictation after cleanup (add-dictation-cleanup D11): the raw words, the text Halo inserts, and how it was made.
/// In memory only; never logged.
public struct CleanedTranscript: Sendable, Equatable {
    /// The raw transcript from the speech service.
    public var transcript: String
    /// The cleaned text, after the casing and spacing pass.
    public var text: String
    /// The rule route's text of the same input (`text` itself unless the model's text was used).
    public var ruleText: String
    public var route: CleanupRoute
    public var reason: CleanupReason
    public var trip: CleanupGuardTrip?
    /// `ModelRegistry.s1MiniQ4KM.id` when the model's text was used, nil for rules or none.
    public var modelID: String?
    /// The cleanup step's time, nil on the `none` route.
    public var milliseconds: Int?
    /// The kind of writing the style came from (add-writing-styles-and-languages D4).
    public var kind: WritingKind
    /// Halo took a final period, so the next dictation in the same place puts it back.
    public var droppedFinalPeriod: Bool
    /// This dictation put back a period Halo had taken, so the insertion carries a leading ".". The controller sets
    /// it; cleanup itself never does.
    public var periodRepaired = false

    public init(
        transcript: String, text: String, ruleText: String? = nil, route: CleanupRoute, reason: CleanupReason,
        trip: CleanupGuardTrip?,
        modelID: String?, milliseconds: Int?, kind: WritingKind = .other, droppedFinalPeriod: Bool = false
    ) {
        self.transcript = transcript
        self.text = text
        self.ruleText = ruleText ?? text
        self.route = route
        self.reason = reason
        self.trip = trip
        self.modelID = modelID
        self.milliseconds = milliseconds
        self.kind = kind
        self.droppedFinalPeriod = droppedFinalPeriod
    }

    /// The `dictation done` line's style codes (D12): the kind, and what happened to the final period. Codes only,
    /// never text.
    public var styleFields: String {
        let period = periodRepaired ? "repaired" : (droppedFinalPeriod ? "dropped" : "kept")
        return "kind=\(kind.rawValue) period=\(period)"
    }

    /// The values dictation history stores next to the raw transcript (add-dictation-history's cleaned fields):
    /// the cleaned text, the model id or "rules" (nil when cleanup was off), and the milliseconds. A filler-only
    /// dictation cleans to nothing; history then keeps the raw words as its text (D11), so Dictations shows them
    /// and offers no Undo AI Edit.
    public var historyFields: (cleanedText: String, cleanupModel: String?, cleanupMilliseconds: Int?) {
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? transcript : text
        return (kept, modelID ?? (route == .none ? nil : "rules"), milliseconds)
    }
}
