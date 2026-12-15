import Testing

@testable import HaloUI

/// add-calendar-views D36: the tip copy and when ⌘T is Calendar's to answer.
@Suite struct CalendarChordTipTests {
    @Test func tipsSayWhereTheViewChordsAre() {
        #expect(
            CalendarChordTip.viewChords.notice(leftCalendar: true)
                == LibraryNotice(
                    text: "To change the calendar view, use ⌃⌘1 to ⌃⌘4, or D, W, M and Y.", action: .backToCalendar))
        #expect(CalendarChordTip.viewChords.notice().action == nil)
        #expect(CalendarChordTip.today.notice() == LibraryNotice(text: "Today is T in Calendar."))
        #expect(Set(CalendarChordTip.allCases.map(\.rawValue)).count == 2)
    }

    @Test func commandTIsFreeUntilTodayNoteBindsIt() {
        #expect(CalendarChordTip.commandTIsFree(registry: .shipping))
        let row = LibraryShortcuts.table(registry: .shipping).first { $0.chord == KeyChord("t", .command) }
        #expect(row?.status == .reserved && row?.owner == "add-notes-editor")
    }
}
