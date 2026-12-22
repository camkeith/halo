import Foundation
import HaloUI

/// Everyone lands on Home's Overview once (add-home-dashboard D2). The calendar migration rewrote a stored
/// `library.mode.home` to `timeline` for people whose mode was the retired Calendar, and a stored Timeline that
/// somebody chose cannot be told from that one, so the first launch with this change forgets the stored Home mode
/// exactly once. After that Home remembers the person's choice as before, and one click restores Timeline.
enum HomeOverviewIntroduction {
    /// Set after the stored mode is forgotten, so this happens at most once.
    static let doneKey = "library.homeOverviewShown"

    /// Forgets a stored Home mode on the first launch with this change; true when it did.
    @discardableResult static func run(defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return false }
        let key = ViewModeMemory.key(for: .home)
        let stored = defaults.string(forKey: key) != nil
        if stored { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: doneKey)
        return stored
    }
}
