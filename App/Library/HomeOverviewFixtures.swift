#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import SwiftUI

    /// Fixed Overview windows for `make snapshots` (add-home-dashboard), over `LibraryFixtures`' clock and library.
    /// Each draws the Overview from fixed values, as the live owner view does from the window and the store.
    extension LibraryFixtures {
        /// Friday 4 December at 14:18 in the fixture's zone, past the morning's Since yesterday.
        @MainActor static var overviewAfternoon: LibraryWindowState {
            var state = shipped(mode: .overview)
            state.fixedNow = overviewDate(day: 0, hour: 14, minute: 18)
            return state
        }

        /// A busy afternoon: a recording, the calendar's line, two causes that need attention, three due items and
        /// today's figures.
        @MainActor static var overviewBusy: NSWindow {
            var state = overviewAfternoon
            state.attention = overviewAttention
            return overview(
                state, live: overviewLive, actions: Array(overviewActions.prefix(3)), calendarLine: overviewNowNext)
        }

        /// The fixture clock's own 7:00: Since yesterday, with a recovered dictation.
        @MainActor static var overviewMorning: NSWindow {
            var state = shipped(mode: .overview)
            state.snapshot.dictations.append(
                LibraryItem(
                    id: "overview-recovered", title: "Dictation",
                    createdAt: overviewDate(day: -1, hour: 17, minute: 40), kind: .dictation,
                    preview: "Ask Jon whether the room is still booked for Monday.", hasCopyText: true,
                    audioMilliseconds: 6_000, recovered: true))
            return overview(state)
        }

        /// Nothing made today or yesterday: one measured sentence.
        @MainActor static var overviewQuiet: NSWindow {
            var state = overviewAfternoon
            state.fixedNow = overviewDate(day: 3, hour: 14, minute: 18)
            return overview(state)
        }

        @MainActor static var overviewFirstRun: NSWindow {
            var state = overviewAfternoon
            state.snapshot = .empty
            return overview(state)
        }

        @MainActor static var overviewManyDue: NSWindow {
            overview(overviewAfternoon, actions: overviewActions)
        }

        @MainActor static var overviewLongText: NSWindow {
            var state = overviewAfternoon
            state.attention = overviewAttention
            let long = """
                Before we close the quarter, send Cameron the renewal numbers, the two new accounts and the pricing \
                for larger teams, then ask Jon what finance needs before the board sees any of it.
                """
            state.snapshot.dictations.append(
                LibraryItem(
                    id: "overview-long", title: "Dictation", createdAt: overviewDate(day: 0, hour: 14, minute: 2),
                    kind: .dictation, preview: long, hasCopyText: true, appName: "Mail", audioMilliseconds: 14_000))
            return overview(
                state,
                actions: [overviewAction("long", long, meeting: "Quarterly planning with the whole team", day: 4)])
        }

        @MainActor static var overviewTeachOffer: NSWindow {
            var state = overviewAfternoon
            state.offersWordCalibration = true
            return overview(state)
        }

        @MainActor static var overviewVoiceOver: NSWindow { overview(voiceOver(overviewAfternoon)) }

        /// The busy page at the smallest window the app allows.
        @MainActor static var overviewNarrow: NSWindow {
            let window = overviewBusy
            window.setContentSize(
                NSSize(width: HaloTokens.Layout.mainWindowWidthMin, height: HaloTokens.Layout.mainWindowHeightMin))
            return window
        }

        // MARK: Values

        @MainActor private static func overview(
            _ state: LibraryWindowState, live: HomeOverviewState.LiveMeeting? = nil,
            actions: [ActionItemsViewState.Row] = [], calendarLine: NowNext<OccurrenceKey>? = nil
        ) -> NSWindow {
            let overview = state.homeOverview(
                liveMeeting: live, actions: actions, hasCalendarLine: calendarLine != nil)
            let line = calendarLine.map {
                AnyView(CalendarNowNextLine(line: $0, lineLimit: nil) { _ in })
            }
            return window(state) { ref in
                guard ref == .homeOverview else { return nil }
                return AnyView(
                    HomeOverviewView(state: .constant(state), overview: overview, calendarLine: line))
            }
        }

        private static func overviewDate(day: Int, hour: Int, minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 4 + day, hour: hour, minute: minute))!
        }

        private static var overviewLive: HomeOverviewState.LiveMeeting {
            .init(
                id: "overview-live", title: "Weekly sync", startedAt: overviewDate(day: 0, hour: 14, minute: 5),
                isPaused: false)
        }

        private static var overviewNowNext: NowNext<OccurrenceKey> {
            let review = OccurrenceKey(itemID: "overview-review", instance: .single)
            let sam = OccurrenceKey(itemID: "overview-one-on-one", instance: .single)
            return NowNext(
                events: [
                    NowNextEvent(
                        key: review, title: "Design review", start: overviewDate(day: 0, hour: 14, minute: 0),
                        end: overviewDate(day: 0, hour: 14, minute: 36)),
                    NowNextEvent(
                        key: sam, title: "1:1 with Jon", start: overviewDate(day: 0, hour: 15, minute: 30),
                        end: overviewDate(day: 0, hour: 16, minute: 0)),
                ], now: overviewDate(day: 0, hour: 14, minute: 18), calendar: calendar, recordServed: false)
        }

        /// The App's own rows for two causes, so the pictures show the words people read.
        private static var overviewAttention: [HomeOverviewState.AttentionRow] {
            [AttentionItem.microphone.row, AttentionItem.typing.row]
        }

        private static func overviewAction(
            _ id: String, _ text: String, meeting: String, day: Int
        ) -> ActionItemsViewState.Row {
            .init(
                action: .init(
                    line: .init(id: id, text: text, anchors: []), dueDay: String(format: "2026-12-%02d", day)),
                meetingID: "m1", meeting: meeting)
        }

        private static var overviewActions: [ActionItemsViewState.Row] {
            [
                "Send the pricing deck to Jon", "Book the demo room", "Reply about the venue",
                "Draft the launch note", "Confirm the offsite headcount", "File the export bug",
                "Share the interview notes",
            ].enumerated().map { index, text in
                overviewAction(
                    "due-\(index)", text, meeting: "Launch review \u{00B7} Dec 1", day: min(index + 1, 4))
            }
        }
    }
#endif
