import Foundation
import HaloUI
import Testing

@testable import Halo

/// Home's Calendar mode retires with the Calendar section (add-calendar-views D2): a stored Calendar mode is
/// rewritten to Timeline once, and the window says once where the calendar went.
@Suite @MainActor struct HomeCalendarModeMigrationTests {
    private func defaults() -> UserDefaults {
        let name = "HomeCalendarModeMigrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func aStoredCalendarModeIsRewrittenOnceWithOneNotice() {
        let defaults = defaults()
        defaults.set("calendar", forKey: "library.mode.home")
        let first = LibraryWindowModel(store: nil, defaults: defaults)
        #expect(defaults.string(forKey: "library.mode.home") == "timeline")
        #expect(first.state.mode(for: .home) == .timeline)
        #expect(first.state.notice == .calendarMoved)
        #expect(first.state.notice?.action == .showCalendar)

        // Even if the value comes back (an old build), the rewrite and the notice never repeat.
        defaults.set("calendar", forKey: "library.mode.home")
        let second = LibraryWindowModel(store: nil, defaults: defaults)
        #expect(second.state.notice == nil)
        #expect(defaults.string(forKey: "library.mode.home") == "calendar")
        #expect(second.state.mode(for: .home) == .timeline)
    }

    @Test func theModeIsRewrittenBeforeMigrationIsMarkedDone() throws {
        let name = "HomeCalendarModeMigrationTests-\(UUID().uuidString)"
        let defaults = try #require(MigrationDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("calendar", forKey: "library.mode.home")

        #expect(HomeCalendarModeMigration.run(defaults: defaults))
        #expect(defaults.modesAtCompletion == ["timeline"])
        #expect(!HomeCalendarModeMigration.run(defaults: defaults))
        #expect(defaults.modesAtCompletion == ["timeline"])
    }

    private final class MigrationDefaults: UserDefaults {
        var modesAtCompletion: [String?] = []

        override func set(_ value: Bool, forKey key: String) {
            if key == "calendar.homeModeMigrated", value {
                modesAtCompletion.append(string(forKey: "library.mode.home"))
            }
            super.set(value, forKey: key)
        }
    }

    @Test func otherModesGetNoNotice() {
        for stored in [nil, "timeline", "list"] {
            let defaults = defaults()
            if let stored { defaults.set(stored, forKey: "library.mode.home") }
            let model = LibraryWindowModel(store: nil, defaults: defaults)
            #expect(model.state.notice == nil)
            #expect(defaults.string(forKey: "library.mode.home") == stored)
            #expect(defaults.bool(forKey: HomeCalendarModeMigration.doneKey))
        }
    }

    @Test func showCalendarSelectsTheSection() {
        let defaults = defaults()
        defaults.set("calendar", forKey: "library.mode.home")
        let model = LibraryWindowModel(store: nil, defaults: defaults)
        var state = model.state
        // The notice's action, as the window applies it.
        state.notice = nil
        state.select(.section(.calendar))
        #expect(state.destination == .section(.calendar))
        #expect(model.state.notice?.action?.title == "Show Calendar")
    }
}
