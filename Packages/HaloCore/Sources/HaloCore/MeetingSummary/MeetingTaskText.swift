/// Compares the words of two action items.
public enum MeetingTaskText {
    /// How alike two tasks are, 0 to 1, or nil when they are not one commitment. Summarize Again uses it to find the new
    /// copy of an item the person touched. Showing a task twice costs a click and hiding another one loses it, so
    /// different names, numbers or verbs, or a "do not" on one side, always make two tasks.
    public static func similarity(_ first: String, _ second: String, sameMoment: Bool) -> Double? {
        if first.lowercased() == second.lowercased() { return 1 }
        let (a, b) = (MeetingSummaryWords.content(first), MeetingSummaryWords.content(second))
        guard !a.isEmpty, !b.isEmpty, !MeetingSummaryWords.differ(first, second) else { return nil }
        let shared = Double(a.intersection(b).count) / Double(a.union(b).count)
        guard shared == 1 || MeetingSummaryWords.verb(first) == MeetingSummaryWords.verb(second) else { return nil }
        return shared >= (sameMoment ? 0.6 : 0.8) ? shared : nil
    }

    /// The share of words two tasks have in common, or nil when there is none or they differ in a name or a
    /// number. A dismissed task that cites the same
    /// moment is the same one in other words, as long as it is about the same thing.
    public static func overlap(_ first: String, _ second: String) -> Double? {
        let (a, b) = (MeetingSummaryWords.content(first), MeetingSummaryWords.content(second))
        let shared = a.intersection(b).count
        guard shared > 0, !MeetingSummaryWords.differ(first, second) else { return nil }
        return Double(shared) / Double(a.union(b).count)
    }
}
