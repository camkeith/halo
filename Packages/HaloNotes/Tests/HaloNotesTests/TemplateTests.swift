import Foundation
import HaloNotes
import Testing

/// `TemplateExpander` and `MomentFormat` (design D16, notes-markdown "Templates
/// without code"). The instant is 2026-12-07T14:02:09 UTC, a Monday.
@Suite struct TemplateTests {
    let locale = Locale(identifier: "en_US_POSIX")
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()
    var date: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 2, second: 9))!
    }

    func expand(_ template: String, title: String = "Q1 plan") -> TemplateExpander.Expansion {
        TemplateExpander.expand(template, title: title, date: date, calendar: calendar, locale: locale)
    }

    func format(_ format: String, at date: Date? = nil) -> String {
        MomentFormat.format(format, date: date ?? self.date, calendar: calendar, locale: locale)
    }

    // MARK: Scenarios

    @Test func dailyTemplate() {
        #expect(expand("# {{date:dddd, D MMMM YYYY}}").text == "# Monday, 7 December 2026")
    }

    @Test func unknownVariable() {
        let template = "From {{tp.file.title}} and {{}} and {{ date }} on {{date}}"
        #expect(expand(template).text == "From {{tp.file.title}} and {{}} and {{ date }} on 2026-12-07")
        #expect(expand("{{{date}}}").text == "{2026-12-07}")
        #expect(expand("Open {{date").text == "Open {{date")
    }

    // MARK: Tokens

    @Test func everyToken() {
        let expected: [(String, String)] = [
            ("YYYY", "2026"), ("YY", "26"), ("MMMM", "December"), ("MMM", "Dec"), ("MM", "12"), ("M", "12"),
            ("DD", "07"), ("D", "7"), ("dddd", "Monday"), ("ddd", "Mon"), ("HH", "14"), ("H", "14"), ("hh", "02"),
            ("h", "2"), ("mm", "02"), ("ss", "09"), ("A", "PM"), ("a", "pm"),
        ]
        for (token, value) in expected {
            #expect(format(token) == value, "\(token)")
            #expect(expand("{{date:\(token)}}").text == value, "\(token)")
            #expect(expand("{{time:\(token)}}").text == value, "\(token)")
        }
    }

    @Test func paddingAndTwelveHourClockInTheMorning() {
        let morning = calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 0, minute: 5, second: 3))!
        #expect(format("YYYY-MM-DD HH:mm:ss", at: morning) == "2026-03-05 00:05:03")
        #expect(format("M/D h:mm A a hh", at: morning) == "3/5 12:05 AM am 12")
        #expect(format("dddd ddd MMM", at: morning) == "Thursday Thu Mar")
    }

    @Test func defaultDateAndTime() {
        #expect(expand("{{date}} {{time}}").text == "2026-12-07 2:02 PM")
        #expect(expand("{{title}}: {{date}}", title: "Weekly review").text == "Weekly review: 2026-12-07")
    }

    /// `{{time}}` follows the hour cycle the Mac's locale prefers (CLOCK TIMES); an explicit format stays literal,
    /// so an Obsidian template with `{{time:HH:mm}}` keeps its 24-hour clock.
    @Test(arguments: [
        ("en_US", "2:02 PM"), ("en_US_POSIX", "2:02 PM"), ("en_GB", "14:02"), ("de_DE", "14:02"),
        ("en_US@hours=h23", "14:02"), ("en_GB@hours=h12", "2:02 pm"), ("ja_JP", "14:02"),
    ])
    func timeFollowsTheHourCycle(_ identifier: String, _ expected: String) {
        let locale = Locale(identifier: identifier)
        #expect(MomentFormat.clockTime(date: date, calendar: calendar, locale: locale) == expected)
        let expansion = TemplateExpander.expand(
            "{{time}} {{time:HH:mm}}", title: "", date: date, calendar: calendar, locale: locale)
        #expect(expansion.text == "\(expected) 14:02")
    }

    @Test func literalTextInAFormatIsKept() {
        #expect(format("YYYY/MM/DD, week of D.") == "2026/12/07, week of 7.")
        #expect(format("dddd D MMM") == "Monday 7 Dec")
        #expect(format("[YYYY] Q") == "[2026] Q")
        #expect(format("") == "")
    }

    // MARK: Taint

    @Test func taintRunsShiftOntoTheExpansion() {
        // "Ask " first-party, "{{date}} pasted" third-party from offset 4, then first-party.
        let template = "Ask {{date}} pasted, then {{title}} end"
        let expansion = expand(template, title: "T")
        #expect(expansion.text == "Ask 2026-12-07 pasted, then T end")
        let pasted = (template as NSString).range(of: "{{date}} pasted")
        let run = expansion.run(start: pasted.location, end: NSMaxRange(pasted))
        let expected = (expansion.text as NSString).range(of: "2026-12-07 pasted")
        #expect(run?.start == expected.location && run?.end == NSMaxRange(expected))

        // A run that starts inside a variable moves to the end of its value.
        let inside = (template as NSString).range(of: "title}} end")
        let shifted = expansion.run(start: inside.location, end: NSMaxRange(inside))
        let tail = (expansion.text as NSString).range(of: " end")
        #expect(shifted?.start == tail.location && shifted?.end == NSMaxRange(tail))

        // A run inside one variable only covers nothing.
        let middle = (template as NSString).range(of: "dat")
        #expect(expansion.run(start: middle.location, end: NSMaxRange(middle)) == nil)

        // The whole template maps onto the whole expansion.
        let whole = expansion.run(start: 0, end: (template as NSString).length)
        #expect(whole?.start == 0 && whole?.end == (expansion.text as NSString).length)
    }

    @Test func literalOffsetsShiftByTheValueLengths() {
        let template = "{{date}}é👍{{time}}!"
        let expansion = expand(template)
        #expect(expansion.text == "2026-12-07é👍2:02 PM!")
        let bang = (template as NSString).range(of: "!").location
        #expect(expansion.offset(forTemplateOffset: bang) == (expansion.text as NSString).range(of: "!").location)
        #expect(expansion.offset(forTemplateOffset: 8) == 10)
    }
}
