import Foundation
import HaloCore
import Testing

@Suite struct CalendarLogLineTests {
    @Test func exactStrings() {
        #expect(
            CalendarLogLine.fetch(events: 42, milliseconds: 7, generation: 3) == "calendar fetch events=42 ms=7 gen=3")
        #expect(CalendarLogLine.changed(coalesced: 5, milliseconds: 220) == "calendar changed coalesced=5 ms=220")
        #expect(CalendarLogLine.access(.fullAccess) == "calendar access state=fullAccess")
        #expect(CalendarLogLine.access(.notDetermined) == "calendar access state=notDetermined")
        #expect(CalendarLogLine.access(.writeOnly) == "calendar access state=writeOnly")
        #expect(CalendarLogLine.access(.denied) == "calendar access state=denied")
        #expect(CalendarLogLine.access(.restricted) == "calendar access state=restricted")
        #expect(CalendarLogLine.popoverDetail(milliseconds: 12) == "calendar popover detail ms=12")
        #expect(CalendarLogLine.stripSettle(days: 3, milliseconds: 280) == "calendar strip settle days=3 ms=280")
        #expect(
            CalendarLogLine.write(action: .move, milliseconds: 18) == "calendar write action=move ms=18")
        #expect(
            CalendarLogLine.writeFailed(action: .delete, reason: .changedElsewhere)
                == "calendar write failed action=delete reason=changedElsewhere")
    }

    @Test func theLoggerHasTheCalendarCategory() {
        // `Logger` does not expose its category; the line below fails to compile if the logger is missing.
        _ = HaloLog.calendar
    }

    /// No builder takes a `String` (or any text) parameter: only counts and closed enum codes (D22).
    @Test func noBuilderTakesText() throws {
        let source = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/HaloCore/Calendar/CalendarLogLine.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let signatures = text.split(separator: "\n").filter { $0.contains("static func ") }
        #expect(signatures.count == 7)
        for signature in signatures {
            let parameters = signature[signature.firstIndex(of: "(")!..<signature.lastIndex(of: ")")!]
            for banned in ["String", "Substring", "StringProtocol", "Character", "URL", "Any"] {
                #expect(!parameters.contains(banned), "\(signature)")
            }
        }
    }
}
