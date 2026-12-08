/// Every calendar log line, built from counts and codes only (add-calendar-views D22). Callers log the returned string
/// on `HaloLog.calendar`; no builder takes a title, location, note, URL, attendee, calendar or account name, or a
/// length, and the only non-number parameter is a closed enum code.
public enum CalendarLogLine {
    /// A fetch finished: how many occurrences it mapped, how long it took and its generation.
    public static func fetch(events: Int, milliseconds: Int, generation: Int) -> String {
        "calendar fetch events=\(events) ms=\(milliseconds) gen=\(generation)"
    }

    /// Change messages coalesced into one refetch, and the time from the first message to the fetch.
    public static func changed(coalesced: Int, milliseconds: Int) -> String {
        "calendar changed coalesced=\(coalesced) ms=\(milliseconds)"
    }

    public static func access(_ state: CalendarAccessState) -> String {
        "calendar access state=\(state.rawValue)"
    }

    /// A popover's detail read for one occurrence.
    public static func popoverDetail(milliseconds: Int) -> String {
        "calendar popover detail ms=\(milliseconds)"
    }

    /// The day strip settled after moving `days` days.
    public static func stripSettle(days: Int, milliseconds: Int) -> String {
        "calendar strip settle days=\(days) ms=\(milliseconds)"
    }
}
