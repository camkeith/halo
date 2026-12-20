import Foundation
import HaloNotes
import HaloPlatform
import HaloUI
import Observation

/// The notes preferences (add-notes-editor D16, D17, D19, D21), stored in `UserDefaults`. Settings › Notes,
/// Dictation and Privacy show them; the coordinator, Today, paste and every `HaloTextView` (through
/// `TextServicesPolicy`) read them.
@MainActor @Observable final class NotesSettings {
    enum Key {
        static let dailyTitleFormat = "notes.dailyTitleFormat"
        static let dailyTemplateID = "notes.dailyTemplateID"
        static let dictationToToday = "notes.dictationToToday"
        static let keepsFormatting = "notes.keepsFormatting"
        static let textServicesAllowed = "notes.textServicesAllowed"
        static let suggestsNames = "graph.suggestsNames"
    }

    /// Obsidian's default daily note title, which also sorts by date.
    static let defaultDailyTitleFormat = "YYYY-MM-DD"

    @ObservationIgnored private let defaults: UserDefaults
    /// Keep dictations, which sets the "Also add to Today" default (D17).
    @ObservationIgnored private let history: DictationHistorySettings
    /// The switch every `HaloTextView` reads (D19).
    @ObservationIgnored private let policy: TextServicesPolicy

    /// The Moment-style format of a daily note's title; blank reads as the default.
    var dailyTitleFormat: String {
        didSet { defaults.set(dailyTitleFormat, forKey: Key.dailyTitleFormat) }
    }

    /// The template a new daily note is made from; nil for None.
    var dailyTemplateID: String? {
        didSet { defaults.set(dailyTemplateID, forKey: Key.dailyTemplateID) }
    }

    /// Settings › Notes › Keep formatting when pasting (on by default, D19).
    var keepsFormatting: Bool {
        didSet { defaults.set(keepsFormatting, forKey: Key.keepsFormatting) }
    }

    /// Settings › Privacy › "Allow Writing Tools, Look Up, Translate and Services in Halo's text" (off, D19).
    var textServicesAllowed: Bool {
        didSet {
            defaults.set(textServicesAllowed, forKey: Key.textServicesAllowed)
            policy.allowed = textServicesAllowed
        }
    }

    /// Settings › Privacy › "Suggest people and companies" (on, add-knowledge-graph).
    var suggestsNames: Bool {
        didSet {
            defaults.set(suggestsNames, forKey: Key.suggestsNames)
            suggestsNamesChanged()
        }
    }
    @ObservationIgnored var suggestsNamesChanged: @MainActor () -> Void = {}

    /// The owner's own choice for "Also add to Today"; nil until they set it.
    private var dictationToTodayChoice: Bool?

    init(defaults: UserDefaults, history: DictationHistorySettings, policy: TextServicesPolicy = .shared) {
        self.defaults = defaults
        self.history = history
        self.policy = policy
        dailyTitleFormat = defaults.string(forKey: Key.dailyTitleFormat) ?? Self.defaultDailyTitleFormat
        dailyTemplateID = defaults.string(forKey: Key.dailyTemplateID)
        keepsFormatting = defaults.object(forKey: Key.keepsFormatting) as? Bool ?? true
        dictationToTodayChoice = defaults.object(forKey: Key.dictationToToday) as? Bool
        textServicesAllowed = defaults.bool(forKey: Key.textServicesAllowed)
        suggestsNames = defaults.object(forKey: Key.suggestsNames) as? Bool ?? true
        policy.allowed = textServicesAllowed
    }

    /// Settings › Reset Settings: every notes preference back to its default (the Open Today shortcut stays, as the
    /// dictation shortcuts do).
    func reset() {
        dailyTitleFormat = Self.defaultDailyTitleFormat
        dailyTemplateID = nil
        keepsFormatting = true
        textServicesAllowed = false
        suggestsNames = true
        dictationToTodayChoice = nil
        for key in [Key.dailyTitleFormat, Key.dailyTemplateID, Key.keepsFormatting, Key.dictationToToday] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Settings › Dictation › "Also add to Today" (D17): on by default, but off while Keep dictations is Don't keep
    /// and the owner never set it, so words they chose not to keep are not kept in a note without their choosing so.
    var dictationToToday: Bool {
        get { dictationToTodayChoice ?? (history.keep != .off) }
        set {
            dictationToTodayChoice = newValue
            defaults.set(newValue, forKey: Key.dictationToToday)
        }
    }

    /// The format in use: the stored one, or the default when it is blank.
    var effectiveDailyTitleFormat: String {
        dailyTitleFormat.trimmingCharacters(in: .whitespaces).isEmpty
            ? Self.defaultDailyTitleFormat : dailyTitleFormat
    }
}

/// Daily note dates and titles (D16): a daily note is found by its local date (`YYYY-MM-DD`), and its title is the
/// date in the owner's format.
struct DailyNoteCalendar {
    var calendar: Calendar
    var locale: Locale

    static var current: DailyNoteCalendar { DailyNoteCalendar(calendar: .current, locale: .current) }

    /// `YYYY-MM-DD` in the local calendar, the store's `daily_date`.
    func dateKey(_ date: Date) -> String {
        MomentFormat.format("YYYY-MM-DD", date: date, calendar: calendar, locale: locale)
    }

    func title(_ date: Date, format: String) -> String {
        MomentFormat.format(format, date: date, calendar: calendar, locale: locale)
    }

    /// The local day `title` names under `format`, or nil when it does not parse or does not format back to
    /// exactly `title` (so "2026-12-08 2" and other titles are not daily notes).
    func date(fromTitle title: String, format: String) -> Date? {
        var pattern = "^"
        var fields: [String] = []
        var rest = Substring(format)
        let symbols = DateFormatter()
        symbols.locale = locale
        symbols.calendar = calendar
        func names(_ list: [String]) -> String {
            "(" + list.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"
        }
        while !rest.isEmpty {
            guard let token = Self.tokens.first(where: { rest.hasPrefix($0) }) else {
                pattern += NSRegularExpression.escapedPattern(for: String(rest.removeFirst()))
                continue
            }
            rest.removeFirst(token.count)
            switch token {
            case "YYYY": pattern += "(\\d{4})"
            case "YY", "MM", "DD", "HH", "hh", "mm", "ss": pattern += "(\\d{2})"
            case "M", "D", "H", "h": pattern += "(\\d{1,2})"
            case "MMMM": pattern += names(symbols.monthSymbols)
            case "MMM": pattern += names(symbols.shortMonthSymbols)
            case "dddd": pattern += names(symbols.weekdaySymbols)
            case "ddd": pattern += names(symbols.shortWeekdaySymbols)
            default:
                pattern += names([
                    symbols.amSymbol, symbols.pmSymbol, symbols.amSymbol.lowercased(), symbols.pmSymbol.lowercased(),
                ])
            }
            fields.append(token)
        }
        pattern += "$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: title, range: NSRange(location: 0, length: (title as NSString).length))
        else { return nil }
        var year: Int?
        var month: Int?
        var day: Int?
        for (index, token) in fields.enumerated() {
            let value = (title as NSString).substring(with: match.range(at: index + 1))
            switch token {
            case "YYYY": year = Int(value)
            case "YY": year = Int(value).map { 2000 + $0 }
            case "MM", "M": month = Int(value)
            case "MMMM": month = symbols.monthSymbols.firstIndex(of: value).map { $0 + 1 }
            case "MMM": month = symbols.shortMonthSymbols.firstIndex(of: value).map { $0 + 1 }
            case "DD", "D": day = Int(value)
            default: break
            }
        }
        guard let year, let month, let day,
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
            self.title(date, format: format) == title
        else { return nil }
        return date
    }

    /// Longest first, as `MomentFormat` reads them.
    private static let tokens = [
        "YYYY", "YY", "MMMM", "MMM", "MM", "M", "DD", "D", "dddd", "ddd", "HH", "H", "hh", "h", "mm", "ss", "A", "a",
    ]
}
