import Foundation
import HaloUI

/// Home's Calendar view mode retired when Calendar became its own section (add-calendar-views D2). A stored
/// `library.mode.home = calendar` is read once, rewritten to `timeline`, and the window says once where the calendar
/// went. `ViewModeMemory` already falls back for a mode a section no longer offers, so only the notice needs the
/// stored value.
enum HomeCalendarModeMigration {
    /// Set after processing the stored mode, so the rewrite and the notice happen at most once.
    static let doneKey = "calendar.homeModeMigrated"

    /// Rewrites a stored Calendar mode for Home; true when it did, so the caller shows the notice.
    static func run(defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return false }
        let key = ViewModeMemory.key(for: .home)
        let wasCalendar = defaults.string(forKey: key) == LibraryViewMode.calendar.rawValue
        if wasCalendar { defaults.set(LibraryViewMode.timeline.rawValue, forKey: key) }
        defaults.set(true, forKey: doneKey)
        return wasCalendar
    }
}
