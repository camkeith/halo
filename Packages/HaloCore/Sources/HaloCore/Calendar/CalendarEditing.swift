/// Whether this build may change the Mac's calendars at all (add-calendar-editing 1.1, build order wave 7).
///
/// EventKit's write behaviour is checked by hand on a throwaway calendar before Halo is trusted with real events
/// (`-HaloCalendarWriteProbe`, check P1). Until that check has run, every way into the write path is absent: New
/// Event, Edit, Delete, the drag handles, the Event menu's write items and the Settings switch. Reading, which has
/// shipped, is untouched.
///
/// Flipping this to `true` is one line, and goes in with the probe's answers and the Privacy Policy and Terms
/// sentences that describe calendar writes (task 1.17). Nothing else reads the probe.
public enum CalendarEditing {
    public static let isAvailable = false
}
