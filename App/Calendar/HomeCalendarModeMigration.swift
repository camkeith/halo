import Foundation
import HaloUI

/// Home's Calendar view mode retired when Calendar became its own section (add-calendar-views D2). A stored
/// `library.mode.home = calendar` is read once, rewritten to `timeline`, and the window says once where the calendar
/// went. `ViewModeMemory` already falls back for a mode a section no longer offers, so only the notice needs the
/// stored value.
enum HomeCalendarModeMigration {
    /// Set once the stored mode has been read, so the rewrite and the notice happen at most once.
    static let doneKey = "calendar.homeModeMigrated"

    /// Rewrites a stored Calendar mode for Home; true when it did, so the caller shows the notice.
    static func run(defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return false }
        defaults.set(true, forKey: doneKey)
        let key = ViewModeMemory.key(for: .home)
        guard defaults.string(forKey: key) == LibraryViewMode.calendar.rawValue else { return false }
        defaults.set(LibraryViewMode.timeline.rawValue, forKey: key)
        return true
    }
}
