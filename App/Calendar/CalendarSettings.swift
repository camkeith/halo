import Foundation
import HaloUI

/// Halo's own calendar settings (add-calendar-views D21, L12): EventKit exposes none of Calendar's, so working hours,
/// the week shape and the display options live here, in UserDefaults. Tests pass `UserDefaults(suiteName:)`.
nonisolated struct CalendarSettings: Equatable, Sendable {
    /// Minutes after midnight: 8:00 AM and 6:00 PM by default.
    var dayStart = 8 * 60
    var dayEnd = 18 * 60
    /// 7, or 5 for weekdays only.
    var daysPerWeek = 7
    /// Swipe moves by Week instead of Day (default Day, the owner's choice, D27).
    var swipeByWeek = false
    /// 1 (Sunday) to 7, or nil for the system's first weekday.
    var firstWeekday: Int?
    var showWeekNumbers = false
    var timeZoneSupport = false
    /// The zone the grid shows with Time zone support on; nil for the Mac's own.
    var displayZoneID: String?
    var showDeclined = false
    /// The person let Halo change calendars (add-calendar-editing D3). Off for everyone until they choose it.
    var editing = false
    /// The Halo kinds drawn on the grid; a kind without a source is never drawn whatever this says.
    var haloKinds: Set<CalendarHaloKind> = Set(CalendarHaloKind.allCases)
    /// ⌘+ and ⌘− (U11).
    var hourHeight: CGFloat = TimeGridLayout<String>.defaultHourHeight

    var weekdaysOnly: Bool { daysPerWeek == 5 }

    /// The display calendar: the Mac's, with the chosen first weekday.
    func calendar(base: Calendar = .current) -> Calendar {
        var calendar = base
        if let firstWeekday { calendar.firstWeekday = firstWeekday }
        if timeZoneSupport, let id = displayZoneID, let zone = TimeZone(identifier: id) { calendar.timeZone = zone }
        return calendar
    }
}

/// Reads and writes `CalendarSettings` under `calendar.*` keys.
nonisolated struct CalendarSettingsStore: Sendable {
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private enum Key {
        static let dayStart = "calendar.dayStart"
        static let dayEnd = "calendar.dayEnd"
        static let daysPerWeek = "calendar.daysPerWeek"
        static let swipeByWeek = "calendar.swipeByWeek"
        static let firstWeekday = "calendar.firstWeekday"
        static let showWeekNumbers = "calendar.showWeekNumbers"
        static let timeZoneSupport = "calendar.timeZoneSupport"
        static let displayZone = "calendar.displayZone"
        static let showDeclined = "calendar.showDeclined"
        static let editing = "calendar.editing"
        static let hiddenCalendars = "calendar.hiddenCalendars"
        static let hiddenHaloKinds = "calendar.hiddenHaloKinds"
        static let hourHeight = "calendar.hourHeight"
    }

    /// D36's one-time tips, stored as shown.
    func tipShown(_ tip: CalendarChordTip) -> Bool { defaults.bool(forKey: tip.rawValue) }

    func markTipShown(_ tip: CalendarChordTip) { defaults.set(true, forKey: tip.rawValue) }

    func loadHiddenCalendars() -> Set<HiddenCalendar> {
        guard let data = defaults.data(forKey: Key.hiddenCalendars) else { return [] }
        return (try? PropertyListDecoder().decode(Set<HiddenCalendar>.self, from: data)) ?? []
    }

    func saveHiddenCalendars(_ hidden: Set<HiddenCalendar>) {
        if hidden.isEmpty {
            defaults.removeObject(forKey: Key.hiddenCalendars)
        } else if let data = try? PropertyListEncoder().encode(hidden) {
            defaults.set(data, forKey: Key.hiddenCalendars)
        }
    }

    func load() -> CalendarSettings {
        var settings = CalendarSettings()
        if let start = defaults.object(forKey: Key.dayStart) as? Int { settings.dayStart = start }
        if let end = defaults.object(forKey: Key.dayEnd) as? Int { settings.dayEnd = end }
        if defaults.integer(forKey: Key.daysPerWeek) == 5 { settings.daysPerWeek = 5 }
        settings.swipeByWeek = defaults.bool(forKey: Key.swipeByWeek)
        let weekday = defaults.integer(forKey: Key.firstWeekday)
        settings.firstWeekday = (1...7).contains(weekday) ? weekday : nil
        settings.showWeekNumbers = defaults.bool(forKey: Key.showWeekNumbers)
        settings.timeZoneSupport = defaults.bool(forKey: Key.timeZoneSupport)
        settings.displayZoneID = defaults.string(forKey: Key.displayZone)
        settings.showDeclined = defaults.bool(forKey: Key.showDeclined)
        settings.editing = defaults.bool(forKey: Key.editing)
        let hidden = Set((defaults.stringArray(forKey: Key.hiddenHaloKinds) ?? []).compactMap(CalendarHaloKind.init))
        settings.haloKinds = Set(CalendarHaloKind.allCases).subtracting(hidden)
        let height = CGFloat(defaults.double(forKey: Key.hourHeight))
        if TimeGridLayout<String>.hourHeights.contains(height) { settings.hourHeight = height }
        return settings
    }

    func save(_ settings: CalendarSettings) {
        defaults.set(settings.dayStart, forKey: Key.dayStart)
        defaults.set(settings.dayEnd, forKey: Key.dayEnd)
        defaults.set(settings.daysPerWeek, forKey: Key.daysPerWeek)
        defaults.set(settings.swipeByWeek, forKey: Key.swipeByWeek)
        defaults.set(settings.firstWeekday ?? 0, forKey: Key.firstWeekday)
        defaults.set(settings.showWeekNumbers, forKey: Key.showWeekNumbers)
        defaults.set(settings.timeZoneSupport, forKey: Key.timeZoneSupport)
        defaults.set(settings.displayZoneID, forKey: Key.displayZone)
        defaults.set(settings.showDeclined, forKey: Key.showDeclined)
        defaults.set(settings.editing, forKey: Key.editing)
        let hidden = Set(CalendarHaloKind.allCases).subtracting(settings.haloKinds).map(\.rawValue).sorted()
        defaults.set(hidden, forKey: Key.hiddenHaloKinds)
        defaults.set(Double(settings.hourHeight), forKey: Key.hourHeight)
    }
}
