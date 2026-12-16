import Foundation
import Testing

@testable import HaloUI

/// add-calendar-views D12, D35: every popover rule for Increase Contrast on and off, and no material anywhere.
@Suite struct PopoverStyleTests {
    @Test func separatorsAndSwatchRingsFollowIncreaseContrast() {
        let plain = PopoverStyle(increaseContrast: false)
        let contrast = PopoverStyle(increaseContrast: true)
        #expect(plain.separator == HaloTokens.Color.rule)
        #expect(contrast.separator == HaloTokens.Color.border)
        #expect(plain.swatchRing == nil && plain.swatchRingWidth == 0)
        #expect(contrast.swatchRing == HaloTokens.Color.border && contrast.swatchRingWidth == 1)
        #expect(!plain.showsSystemBorder && contrast.showsSystemBorder)
        #expect(plain.skeleton.token == HaloTokens.Color.sunken && plain.skeleton.opacity == 1)
        #expect(contrast.skeleton.token == HaloTokens.Color.border && contrast.skeleton.opacity == 0.4)
    }

    @Test func clickableRowsAndPlainButtonsStepToSunkenOnHover() {
        for contrast in [false, true] {
            let style = PopoverStyle(increaseContrast: contrast)
            #expect(style.rowFill(hovered: false) == .none)
            #expect(style.rowFill(hovered: true) == .token(HaloTokens.Color.sunken))
            #expect(style.rowFill(hovered: true, selected: true) == .token(HaloTokens.Color.selection))
            #expect(style.rowFill(hovered: true, enabled: false) == .none)
            #expect(style.linkInk(hovered: false) == HaloTokens.Color.ink2)
            #expect(style.linkInk(hovered: true) == HaloTokens.Color.ink)
        }
    }

    @Test func noStyleResolvesToAMaterialOrAGoldToken() {
        let gold = [HaloTokens.Color.goldInk, HaloTokens.Color.goldWash]
        for contrast in [false, true] {
            let style = PopoverStyle(increaseContrast: contrast)
            #expect(style.contentBackground == .none)
            #expect(style.scrollBackground == .none)
            // Issue #201: the hidden-calendars list over the header text is opaque stone, not see-through glass.
            #expect(style.hiddenCalendarsBackground == .token(HaloTokens.Color.surface))
            let fills = [true, false].flatMap { hovered in
                [true, false].map { style.rowFill(hovered: hovered, selected: $0) }
            }
            for fill in fills {
                if case .token(let token) = fill {
                    #expect(!gold.contains(token))
                    #expect(token.light >> 24 == 0, "tokens are opaque RGB")
                }
            }
            #expect(!gold.contains(style.separator))
        }
    }

    @Test func hoverTimingAndReduceMotion() {
        let normal = PopoverStyle(increaseContrast: false)
        #expect(normal.hoverIn > 0.09 && normal.hoverIn <= 0.12)
        #expect(normal.hoverOut > normal.hoverIn)
        let still = PopoverStyle(increaseContrast: false, reduceMotion: true)
        #expect(still.hoverIn == 0 && still.hoverOut == 0)
        #expect(still.contentFade == 0.12)
    }

    @Test func widthsAndMaximumHeight() {
        #expect(PopoverStyle.Width.event == 320 && PopoverStyle.Width.haloItem == 320)
        #expect(PopoverStyle.Width.overflow == 320 && PopoverStyle.Width.hiddenCalendars == 280)
        #expect(PopoverStyle.maximumHeight(visibleHeight: 1000) == 640)
        #expect(PopoverStyle.maximumHeight(visibleHeight: 600) == 576)
        #expect(PopoverStyle.titleSize == 17 && PopoverStyle.titleWeightIsSemibold)
    }
}

/// add-calendar-views D18, review I9: the hidden button's words and the hidden-calendars popover's rows.
@Suite struct HiddenCalendarsPopoverStateTests {
    typealias State = HiddenCalendarsPopoverState<String, String>

    @Test func summaryForCalendarsOnlyKindsOnlyAndBoth() {
        #expect(HiddenSummary.text(calendars: 0, kinds: []) == nil)
        #expect(HiddenSummary.text(calendars: 1, kinds: []) == "1 calendar hidden")
        #expect(HiddenSummary.text(calendars: 2, kinds: []) == "2 calendars hidden")
        #expect(HiddenSummary.text(calendars: 0, kinds: ["Dictations"]) == "Dictations hidden")
        #expect(
            HiddenSummary.text(calendars: 0, kinds: ["Dictations", "Meetings"]) == "Dictations and Meetings hidden")
        #expect(HiddenSummary.text(calendars: 2, kinds: ["Dictations"]) == "2 calendars and Dictations hidden")
        #expect(
            HiddenSummary.text(calendars: 1, kinds: ["Dictations", "Meetings"])
                == "1 calendar, Dictations and Meetings hidden")
    }

    private let calendars: [State.Calendar] = [
        .init(id: "work", title: "Work", accountID: "icloud", accountTitle: "iCloud"),
        .init(id: "team", title: "Team", accountID: "google", accountTitle: "Google"),
        .init(id: "home", title: "Home", accountID: "icloud", accountTitle: "iCloud"),
        .init(id: "local", title: "On My Mac", accountID: "local", accountTitle: "On My Mac"),
    ]

    @Test func rowsAreTheHiddenCalendarsGroupedByAccountThenTheKinds() {
        let state = State(calendars: calendars, hidden: ["home", "team", "work"], hiddenKinds: ["Dictations"])
        #expect(state.accounts.map(\.title) == ["iCloud", "Google"])
        #expect(state.accounts[0].calendars.map(\.id) == ["work", "home"])
        #expect(state.accounts[1].calendars.map(\.id) == ["team"])
        #expect(state.rows == [.calendar("work"), .calendar("home"), .calendar("team"), .kind("Dictations")])
        #expect(state.initialSelection == .calendar("work"))
    }

    @Test func accountsWithTheSameTitleShareOneHeader() {
        let others: [State.Calendar] = [
            .init(id: "holidays", title: "US Holidays", accountID: "subscribed", accountTitle: "Other"),
            .init(id: "birthdays", title: "Birthdays", accountID: "birthdays", accountTitle: "Other"),
            .init(id: "work", title: "Work", accountID: "icloud", accountTitle: "iCloud"),
        ]
        let state = State(calendars: others, hidden: ["holidays", "birthdays", "work"], hiddenKinds: [])
        #expect(state.accounts.map(\.title) == ["Other", "iCloud"])
        #expect(state.accounts[0].id == "subscribed")
        #expect(state.accounts[0].calendars.map(\.id) == ["holidays", "birthdays"])
    }

    @Test func arrowsStayInTheList() {
        let state = State(calendars: calendars, hidden: ["work", "team"], hiddenKinds: ["Dictations"])
        #expect(state.move(from: .calendar("work"), by: 1) == .calendar("team"))
        #expect(state.move(from: .kind("Dictations"), by: 1) == .kind("Dictations"))
        #expect(state.move(from: .calendar("work"), by: -1) == .calendar("work"))
        #expect(state.move(from: nil, by: 1) == .calendar("work"))
    }

    @Test func aCheckedRowStaysWhileTheHeaderCountFollows() {
        // The state is built once at open; showing "work" changes only what the header counts.
        let state = State(calendars: calendars, hidden: ["work", "team"], hiddenKinds: [])
        #expect(State.header(hiddenCalendars: 2, hiddenKinds: []) == "2 calendars hidden")
        #expect(State.header(hiddenCalendars: 1, hiddenKinds: []) == "1 calendar hidden")
        #expect(state.rows.count == 2)
        #expect(State.header(hiddenCalendars: 0, hiddenKinds: []) == nil)
    }
}

/// add-calendar-views D16: the day and cluster overflow list.
@Suite struct OverflowPopoverStateTests {
    typealias State = OverflowPopoverState<String>
    private let la = CalendarTestSupport.losAngeles

    private func at(_ hour: Int, _ minute: Int = 0) -> Date { CalendarTestSupport.at(la, 2026, 12, 9, hour, minute) }

    private func row(_ key: String, _ start: Int, _ end: Int, allDay: Bool = false) -> State.Row {
        State.Row(key: key, title: key, start: at(start), end: at(end), isAllDay: allDay)
    }

    @Test func allDayFirstThenTimedInStartOrderLongerFirst() {
        let state = State(
            day: at(0),
            rows: [row("late", 16, 17), row("holiday", 0, 24, allDay: true), row("short", 9, 10), row("long", 9, 12)],
            calendar: la)
        #expect(state.rows.map(\.key) == ["holiday", "long", "short", "late"])
        #expect(state.header == "Wednesday, December 9")
        #expect(state.selected == "holiday")
    }

    @Test func tenRowsAreVisibleThenTheListScrolls() {
        let ten = (0..<10).map { row("e\($0)", 8 + $0 % 8, 9 + $0 % 8) }
        #expect(!State(day: at(0), rows: ten, calendar: la).scrolls)
        #expect(State(day: at(0), rows: ten + [row("e10", 18, 19)], calendar: la).scrolls)
        #expect(State.visibleRowLimit == 10)
    }

    @Test func clusterHeaderNamesItsSpan() {
        let state = State(clusterOf: [row("b", 15, 16), row("a", 14, 15), row("c", 14, 16)], calendar: la)
        #expect(state.header == "Wednesday, December 9 · 2 to 4 PM")
        #expect(state.rows.map(\.key) == ["c", "a", "b"])
    }

    @Test func pushAndBackKeepTheSelectedRowAndTheWidth() {
        var state = State(day: at(0), rows: [row("a", 9, 10), row("b", 10, 11), row("c", 11, 12)], calendar: la)
        state.move(1)
        #expect(state.selected == "b")
        state.push("b")
        #expect(state.pushed == "b")
        let wentBack = state.back()
        #expect(wentBack)
        #expect(state.pushed == nil && state.selected == "b")
        let wentBackAgain = state.back()
        #expect(!wentBackAgain, "Esc on the list closes the popover")
        state.move(5)
        #expect(state.selected == "c")
        state.move(-9)
        #expect(state.selected == "a")
        #expect(State.width == 320)
    }

    @Test func openInDayViewIsOmittedInDayView() {
        #expect(State.showsOpenInDayView(inDayView: false))
        #expect(!State.showsOpenInDayView(inDayView: true))
    }
}
