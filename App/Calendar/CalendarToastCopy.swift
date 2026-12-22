import Foundation

/// Every word a calendar change can say (add-calendar-editing D13). Each is fixed: none takes a title, a place, a
/// person or an account, so event text cannot reach a toast.
nonisolated enum CalendarToastCopy {
    static let added = "Event added"
    static let addedHidden = "That calendar is hidden in Halo."
    static let changed = "Event changed"
    static let moved = "Event moved"
    static let deleted = "Event deleted"
    static let undo = "Undo"
    static let noneWritable = "None of your calendars can be changed in Halo."

    /// Why nothing happened. `undoing` changes only the sentence for an event edited elsewhere.
    static func failure(_ error: CalendarWriteError, undoing: Bool) -> String {
        switch error {
        case .changedElsewhere:
            "The event changed in another app. Nothing was \(undoing ? "undone" : "saved")."
        case .gone: "The event was deleted in another app."
        case .accessLost: "Halo can't change your calendar anymore."
        case .ambiguous: "Halo couldn't tell which event to change. Nothing was saved."
        case .readOnly: "This event can't be changed in Halo."
        case .invalidDates: "Those dates don't work."
        // EKError 10, then 7 and 8.
        case .refused(code: 10): "Another event in this series is already on that day."
        case .refused(code: 7), .refused(code: 8): "The event or its alert is longer than the time between repeats."
        case .refused, .unsupported: "Your calendar account didn't accept the change."
        }
    }
}
