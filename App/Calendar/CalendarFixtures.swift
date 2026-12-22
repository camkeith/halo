#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloData
    import HaloPlatform
    import HaloUI
    import SwiftUI
    import Synchronization

    /// A fixed period title for the native Go to Date popover. No calendar store is opened.
    enum CalendarSnapshotFixture {
        private enum FixtureError: Error { case missingAnchor }

        static func makeWindow(typed: Bool = false) -> NSWindow {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: "en_US")
            calendar.timeZone = .gmt
            let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7))!
            let provider = SharedCalendarDatePickerProvider(calendar: calendar, now: day)
            if typed { provider.state.type("next March") }
            let content = SnapshotTitle(provider: provider, context: .fixed(now: day, calendar: calendar))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 420, height: 120), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Calendar"
            window.contentViewController = NSHostingController(rootView: content)
            return window
        }

        static func openGoToDate(in window: NSWindow) throws -> @MainActor () -> Void {
            guard let content = window.contentViewController as? NSHostingController<SnapshotTitle> else {
                throw FixtureError.missingAnchor
            }
            let provider = content.rootView.provider
            provider.isGoToDateShown = true
            return { provider.closeGoToDate(restoreFocus: false) }
        }

        private struct SnapshotTitle: View {
            @Bindable var provider: SharedCalendarDatePickerProvider
            let context: DatePickerContext

            var body: some View {
                Button("December 7, 2026") { provider.isGoToDateShown.toggle() }
                    .datePickerPopover(
                        isPresented: $provider.isGoToDateShown, state: $provider.state, context: context,
                        control: provider.control, onApply: provider.apply
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// A Halo item source with fixed items, for the kinds develop has no source for yet (meetings, recordings) and for
    /// snapshots and the agent QA pass (add-calendar-views D7, D29). Debug only.
    nonisolated final class CalendarFixtureSource: CalendarHaloItemSource {
        let kind: CalendarHaloKind
        private let all: [CalendarHaloItem]
        /// Items deleted while a popover is open (`calendar-popover-dictation-deleted`), as Dictations would.
        private let removed = Mutex<Set<String>>([])

        init(kind: CalendarHaloKind, items: [CalendarHaloItem]) {
            self.kind = kind
            all = items.filter { $0.kind == kind }
        }

        func remove(id: String) {
            removed.withLock { _ = $0.insert(id) }
        }

        func items(in interval: DateInterval) async throws -> [CalendarHaloItem] {
            let removed = removed.withLock { $0 }
            return all.filter {
                !removed.contains($0.id) && $0.start < interval.end
                    && ($0.end > interval.start || $0.start >= interval.start)
            }
        }

        /// Fixtures never change.
        func changes() -> AsyncStream<Void> {
            AsyncStream { $0.finish() }
        }

        /// Meetings on the day of `day` in `calendar`, one per popover state D15 names: linked with a summary and
        /// next steps, transcript only, writing the final transcript, interrupted, and live.
        static func meetings(on day: Date, calendar: Calendar) -> CalendarFixtureSource {
            let at = { (hour: Int, minute: Int) in
                calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            }
            let items = [
                CalendarHaloItem(
                    id: "fixture-meeting-review", kind: .meeting, start: at(9, 0), end: at(9, 45),
                    title: "Design review",
                    linkedEvent: OccurrenceKey(itemID: "fixture-design-review", instance: .single),
                    sourceApp: "Zoom", summaryFirstLine: "Ship the calendar section behind the new router.",
                    openNextSteps: 2),
                CalendarHaloItem(
                    id: "fixture-meeting-standup", kind: .meeting, start: at(10, 0), end: at(10, 20),
                    title: "Standup", sourceApp: "Google Meet"),
                CalendarHaloItem(
                    id: "fixture-meeting-writing", kind: .meeting, start: at(11, 0), end: at(11, 30),
                    title: "Pricing sync", state: .writing, sourceApp: "Zoom"),
                CalendarHaloItem(
                    id: "fixture-meeting-interrupted", kind: .meeting, start: at(12, 30), end: at(12, 50),
                    title: "Vendor call", state: .interrupted),
                CalendarHaloItem(
                    id: "fixture-meeting-live", kind: .meeting, start: at(14, 0), end: at(14, 30),
                    title: "Customer interview", state: .writing, sourceApp: "Zoom", isLive: true),
            ]
            return CalendarFixtureSource(kind: .meeting, items: items)
        }

        /// One imported recording on the day of `day` (D15: provisional fields until add-recording-import).
        static func recordings(on day: Date, calendar: Calendar) -> CalendarFixtureSource {
            let start = calendar.date(bySettingHour: 16, minute: 0, second: 0, of: day) ?? day
            let item = CalendarHaloItem(
                id: "fixture-recording-lecture", kind: .recording, start: start, end: start.addingTimeInterval(50 * 60),
                title: "Lecture 12: Distributed systems",
                summaryFirstLine: "Consensus needs a majority to make progress.",
                openNextSteps: 1)
            return CalendarFixtureSource(kind: .recording, items: [item])
        }
    }

    /// Serves every calendar action with fixture state, for snapshots and the agent QA pass (D19). `perform` records
    /// the call instead of navigating to a page that does not exist on develop. Debug only.
    final class CalendarFixtureRouter: CalendarLinkRouter {
        private(set) var performed: [CalendarAction] = []
        private(set) var armed: Set<OccurrenceKey>
        /// Offers Edit, Duplicate and Delete, as a build that may change calendars does (add-calendar-editing).
        var offersChanges = false

        init(armed: Set<OccurrenceKey> = []) {
            self.armed = armed
        }

        func availability(_ action: CalendarAction) -> CalendarActionAvailability {
            switch action {
            case .openInCalendar: .shown(help: "Opens the Calendar app")
            case .openCalendarAccessSettings: .shown(help: "Opens Privacy & Security › Calendars")
            case .join: .shown(help: "Opens the call in your browser")
            case .openURL: .shown(help: "Opens in your browser")
            case .copyLink: .shown(help: "Copies the link")
            case .openDictation: .shown(help: "Opens in Dictations")
            case .copyDictation: .shown(help: "Copies the dictation")
            case .openMeeting: .shown(help: "Opens the meeting")
            case .openRecording: .shown(help: "Opens the recording")
            case .openNote: .shown(help: "Opens the note")
            case .recordIntent, .setRecordIntent: .shown(help: "Record When It Starts")
            case .forgetRecordIntent: .shown(help: "")
            case .deleteEvent, .editEvent, .duplicateEvent: offersChanges ? .shown(help: "") : .hidden
            }
        }

        func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { armed.contains(key) }

        @discardableResult func perform(_ action: CalendarAction) async -> Bool {
            performed.append(action)
            switch action {
            case .setRecordIntent(let key, let on):
                if on { armed.insert(key) } else { armed.remove(key) }
            case .forgetRecordIntent(let key):
                armed.remove(key)
            default:
                break
            }
            return true
        }
    }

    // MARK: The Calendar section for snapshots (add-calendar-views D37, task 14.1)

    /// Fixed calendars and events for the Calendar section's snapshots: the week of Monday, December 7, 2026 in Los
    /// Angeles, calendars in iCloud, Google and On My Mac, invitations, a weekly series, Birthdays and Holidays, a
    /// dense cluster, a canceled event and an upcoming call. Never the real calendar; nothing changes.
    nonisolated final class CalendarFixtureBackend: CalendarBackend, Sendable {
        struct Event: Sendable {
            var fields: EventKitEventFields
            var organizer: String?
            var invitees: [String] = []
            var reply: EventKitParticipantSummary.Status?
            var notes: String?
            var alarms: [CalendarAlert] = []
            /// Seconds reading invitee names blocks the store's queue, so an opening popover draws its loading rows
            /// (`calendar-popover-loading`).
            var detailStallSeconds: TimeInterval = 0
        }

        let failsFetch: Bool
        let stallSeconds: TimeInterval
        let calendarList: [EventKitCalendarFields]
        /// What the fixture's "Calendar app" holds now; the snapshot hooks change it to draw an event changed, moved or
        /// deleted elsewhere, or access revoked, while a popover is open (D14).
        private let state: Mutex<(authorization: CalendarAccessState, events: [Event])>

        var authorization: CalendarAccessState { state.withLock { $0.authorization } }
        var eventList: [Event] { state.withLock { $0.events } }

        /// The Mac's time zone as EventKit reads it; nil reads `TimeZone.current` at each read, as EventKit does.
        let systemZone: TimeZone?

        init(
            authorization: CalendarAccessState = .fullAccess, failsFetch: Bool = false,
            calendars: [EventKitCalendarFields] = CalendarSnapshotData.calendars,
            events: [Event] = CalendarSnapshotData.events, stallSeconds: TimeInterval = 0, systemZone: TimeZone? = nil
        ) {
            self.failsFetch = failsFetch
            self.stallSeconds = stallSeconds
            self.systemZone = systemZone
            calendarList = calendars
            state = Mutex((authorization, events))
        }

        /// Changes every occurrence of `itemID`, as an edit in another app would.
        func update(itemID: String, _ change: @Sendable (inout Event) -> Void) {
            state.withLock { state in
                for index in state.events.indices where state.events[index].fields.itemID == itemID {
                    change(&state.events[index])
                }
            }
        }

        func remove(itemID: String) {
            state.withLock { $0.events.removeAll { $0.fields.itemID == itemID } }
        }

        func revokeAccess() {
            state.withLock { $0.authorization = .denied }
        }

        func authorizationStatus() -> CalendarAccessState { authorization }
        func requestFullAccess() async throws -> Bool { authorization == .fullAccess }
        func calendars() -> [EventKitCalendarFields] { calendarList }

        func events(in interval: DateInterval, calendarIDs: [String]?) throws -> [any CalendarEventRecord] {
            if failsFetch { throw CalendarFixtureFetchFailed() }
            // Runs on the store's own serial queue, never the main thread (the loading skeleton fixture).
            if stallSeconds > 0 { Thread.sleep(forTimeInterval: stallSeconds) }
            return
                deliveredEvents
                .filter { event in
                    (calendarIDs?.contains(event.fields.calendarID) ?? true)
                        && event.fields.start < interval.end && event.fields.end > interval.start
                }
                .sorted { $0.fields.start < $1.fields.start }
                .map { CalendarFixtureRecord(event: $0) }
        }

        func event(withIdentifier itemID: String) -> (any CalendarEventRecord)? {
            deliveredEvents.filter { $0.fields.itemID == itemID }.min { $0.fields.start < $1.fields.start }
                .map { CalendarFixtureRecord(event: $0) }
        }

        /// The events as EventKit hands them over on this Mac (`CalendarSnapshotData.delivered`).
        private var deliveredEvents: [Event] {
            let zone = systemZone ?? .current
            return eventList.map { event in
                var event = event
                event.fields = CalendarSnapshotData.delivered(event.fields, in: zone)
                return event
            }
        }

        func refreshSourcesIfNecessary() {}
        func reset() {}

        @MainActor func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> any CalendarChangeObservation {
            CalendarFixtureObservation()
        }
    }

    nonisolated struct CalendarFixtureFetchFailed: Error {}

    @MainActor final class CalendarFixtureObservation: CalendarChangeObservation {
        func cancel() {}
    }

    nonisolated final class CalendarFixtureRecord: CalendarEventRecord {
        let event: CalendarFixtureBackend.Event
        var fields: EventKitEventFields { event.fields }

        init(event: CalendarFixtureBackend.Event) {
            self.event = event
        }

        func participantSummary() -> EventKitParticipantSummary {
            EventKitParticipantSummary(organizerIsSomeoneElse: event.organizer != nil, currentUserStatus: event.reply)
        }

        func participants() -> EventKitParticipants {
            // Runs on the store's own serial queue, never the main thread.
            if event.detailStallSeconds > 0 { Thread.sleep(forTimeInterval: event.detailStallSeconds) }
            let mail = { (name: String) in
                URL(string: "mailto:\(name.lowercased().replacingOccurrences(of: " ", with: "."))@example.com")
            }
            return EventKitParticipants(
                organizer: event.organizer.map {
                    EventKitParticipantFields(name: $0, url: mail($0), isCurrentUser: false)
                },
                attendees: event.invitees.map {
                    EventKitParticipantFields(name: $0, url: mail($0), isCurrentUser: false)
                })
        }

        func notes() -> String? { event.notes }
        func alarms() -> [CalendarAlert] { event.alarms }
        func refresh() -> Bool { true }
    }

    /// Opens nothing: Calendar.app and the browser resolve to fixed paths, so tooltips are the same on every Mac.
    final class CalendarFixtureWorkspace: CalendarWorkspace {
        func applicationURL(toOpen url: URL) -> URL? { URL(filePath: "/Applications/Safari.app") }
        func applicationURL(bundleIdentifier: String) -> URL? {
            URL(filePath: "/System/Applications/Calendar.app")
        }
        func open(_ url: URL) {}
        func open(_ url: URL, withApplicationAt app: URL) {}
        func openApplication(at url: URL) {}
    }

    /// A clock that never ticks.
    final class CalendarFixedClock: CalendarClock {
        let now: Date
        init(now: Date) { self.now = now }
        func ticks() -> AsyncStream<Date> { AsyncStream { _ in } }
    }

    /// The fixture's calendars, events and dictations, around Monday, December 7, 2026 at 2:18 PM in Los Angeles.
    nonisolated enum CalendarSnapshotData {
        static let zone = TimeZone(identifier: "America/Los_Angeles")!

        static var calendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            calendar.locale = Locale(identifier: "en_US")
            return calendar
        }

        static var now: Date { at(7, 14, 18) }

        static func at(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        /// `fields` as EventKit delivers them on a Mac in `system`. EventKit gives an all-day or floating event's dates
        /// at its wall clock in the Mac's time zone, and the store reads them in `TimeZone.current`; the fixture writes
        /// every wall clock in Los Angeles. Without this move, a Mac in another zone (a CI runner in UTC) drew each
        /// all-day event across two days and a floating one at another hour. Timed events are absolute and stay.
        static func delivered(_ fields: EventKitEventFields, in system: TimeZone) -> EventKitEventFields {
            guard fields.isAllDay || fields.timeZone == nil else { return fields }
            var target = Calendar(identifier: .gregorian)
            target.timeZone = system
            let source: Calendar = Self.calendar
            func move(_ date: Date) -> Date {
                let wallClock = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                return target.date(from: wallClock) ?? date
            }
            var fields = fields
            fields.start = move(fields.start)
            fields.end = move(fields.end)
            fields.occurrenceDate = fields.occurrenceDate.map(move)
            return fields
        }

        private static func color(_ red: Double, _ green: Double, _ blue: Double) -> CalendarColor {
            CalendarColor(
                light: CalendarRGBA(red: red, green: green, blue: blue),
                dark: CalendarRGBA(red: min(1, red + 0.08), green: min(1, green + 0.08), blue: min(1, blue + 0.08)))
        }

        private static func calendar(
            _ id: String, _ title: String, source: String, sourceTitle: String, color: CalendarColor,
            type: EventKitCalendarFields.CalendarType = .calDAV,
            sourceType: EventKitCalendarFields.SourceType = .calDAV,
            subscribed: Bool = false, writable: Bool = true
        ) -> EventKitCalendarFields {
            EventKitCalendarFields(
                id: id, title: title, sourceID: source, sourceTitle: sourceTitle, sourceType: sourceType, type: type,
                isSubscribed: subscribed, allowsContentModifications: writable, color: color)
        }

        /// Apple's preset colors, approximately: blue, green, orange, purple, red, brown and yellow.
        static let calendars: [EventKitCalendarFields] = [
            calendar("work", "Work", source: "icloud", sourceTitle: "iCloud", color: color(0.10, 0.48, 0.96)),
            calendar("home", "Home", source: "icloud", sourceTitle: "iCloud", color: color(0.20, 0.72, 0.30)),
            calendar("team", "Team", source: "google", sourceTitle: "Google", color: color(0.98, 0.58, 0.04)),
            calendar(
                "family", "Family", source: "local", sourceTitle: "On My Mac", color: color(0.68, 0.32, 0.87),
                type: .local, sourceType: .local),
            calendar(
                "holidays", "US Holidays", source: "subscribed", sourceTitle: "Other", color: color(0.96, 0.22, 0.25),
                type: .subscription, sourceType: .subscribed, subscribed: true, writable: false),
            calendar(
                "birthdays", "Birthdays", source: "birthdays", sourceTitle: "Other", color: color(0.64, 0.52, 0.36),
                type: .birthday, sourceType: .birthdays, writable: false),
        ]

        private static func fields(
            _ id: String, _ title: String, calendar: String = "work", start: Date, minutes: Int = 60,
            allDay: Bool = false, days: Int = 1, location: String? = nil, url: URL? = nil, repeats: Bool = false,
            detached: Bool = false, notes: Bool = false, attendees: Bool = false, alarms: Bool = false,
            status: CalendarEventStatus = .none, timeZone: TimeZone?? = nil
        ) -> EventKitEventFields {
            let end =
                allDay
                ? Self.calendar.date(byAdding: .day, value: days, to: start)!
                : start.addingTimeInterval(Double(minutes) * 60)
            return EventKitEventFields(
                itemID: id, externalID: "ext-\(id)", calendarID: calendar, title: title, start: start, end: end,
                isAllDay: allDay, timeZone: allDay ? nil : (timeZone ?? zone),
                occurrenceDate: repeats ? start : nil, isDetached: detached, hasRecurrenceRules: repeats,
                recurrence: repeats ? .rule(RecurrenceRuleValue(.weekly)) : nil, location: location, url: url,
                hasNotes: notes, hasAttendees: attendees, hasAlarms: alarms, availability: .busy, status: status)
        }

        typealias Event = CalendarFixtureBackend.Event

        static let events: [Event] = {
            var events: [Event] = []
            // A weekly standup, Monday to Friday.
            for day in 7...11 {
                events.append(
                    Event(fields: fields("standup", "Standup", start: at(day, 9, 30), minutes: 15, repeats: true)))
            }
            events += [
                // Monday: in progress at 2:18 PM, a call starting in 6 minutes, and an evening event.
                Event(
                    fields: fields(
                        "design-review", "Design review", start: at(7, 13, 30), location: "Studio 4", notes: true,
                        attendees: true, alarms: true),
                    invitees: ["Cameron", "Jon"],
                    notes: "Walk through the calendar section and the popovers.", alarms: [.relative(-600)]),
                Event(
                    fields: fields(
                        "customer-call", "Customer call", calendar: "team", start: at(7, 14, 24), minutes: 30,
                        location: "https://zoom.us/j/5550100")),
                Event(
                    fields: fields("dinner", "Dinner with Jon", calendar: "home", start: at(7, 18, 30), minutes: 90)),
                Event(
                    fields: fields(
                        "holiday", "Pearl Harbor Remembrance Day", calendar: "holidays", start: at(7), allDay: true)),
                // Tuesday: an invitation and a long title.
                Event(
                    fields: fields(
                        "planning", "Quarterly planning", calendar: "team", start: at(8, 14), attendees: true),
                    organizer: "Cameron", invitees: ["Jon", "Cameron"], reply: .pending),
                Event(
                    fields: fields(
                        "alex-sync", "Sync with Cameron about the launch plan and the pricing page", start: at(8, 11))),
                // Wednesday: five overlapping events and a birthday.
                Event(
                    fields: fields("mom-birthday", "Mom's birthday", calendar: "birthdays", start: at(9), allDay: true)),
                Event(fields: fields("cluster-a", "Hiring sync", start: at(9, 14), minutes: 60)),
                Event(fields: fields("cluster-b", "Roadmap review", calendar: "team", start: at(9, 14), minutes: 90)),
                Event(fields: fields("cluster-c", "Support rotation handoff", start: at(9, 14, 30), minutes: 60)),
                Event(fields: fields("cluster-d", "Budget check", calendar: "home", start: at(9, 15), minutes: 45)),
                Event(
                    fields: fields(
                        "cluster-e", "Interview: design", calendar: "team", start: at(9, 15, 15), minutes: 45)),
                // Thursday: the dentist, a tentative lunch.
                Event(
                    fields: fields(
                        "dentist", "Dentist appointment", calendar: "home", start: at(10, 8),
                        location: "Bright Smiles, 410 Elm St")),
                Event(
                    fields: fields("lunch", "Lunch with Jon", calendar: "team", start: at(10, 12), attendees: true),
                    organizer: "Jon", invitees: ["Jon"], reply: .tentative),
                // Friday: a canceled demo and a two-day offsite.
                Event(
                    fields: fields(
                        "vendor-demo", "Vendor demo", calendar: "team", start: at(11, 10),
                        url: URL(string: "https://zoom.us/j/5550111"),
                        status: .canceled)),
                Event(
                    fields: fields("offsite", "Team offsite", calendar: "family", start: at(11), allDay: true, days: 2)),
            ]
            return events
        }()

        /// `count` overlapping events on Thursday from 1 PM, one every `every` minutes and 90 minutes long, across
        /// the fixture's writable calendars, for the Week and Day overlap entries (issue #201): a Week column lists 3
        /// and 5 of them in full and shows 10 as the rows that fit, then "+N more". With `every` 0 they all start at
        /// 1 PM, so even Day's wide column has more events than columns and rows.
        static func overlapEvents(_ count: Int, every: Int = 10) -> [Event] {
            let titles = [
                "Design crit", "Hiring panel", "Roadmap sync", "Budget review", "Vendor call", "Sprint planning",
                "Interview loop", "Ops handoff", "Pricing review", "Launch check", "Partner sync", "Design QA",
                "Hiring debrief", "Release notes",
            ]
            let calendars = ["work", "team", "home", "family"]
            return (0..<count).map { index in
                Event(
                    fields: fields(
                        "overlap-\(index)", titles[index % titles.count], calendar: calendars[index % calendars.count],
                        start: at(10, 13, 0).addingTimeInterval(Double(index * every) * 60), minutes: 90))
            }
        }

        /// Invitations in the reply states the base week lacks, for `calendar-week-statuses` and the popover entries:
        /// accepted, declined (drawn with Show declined events on) and an event the user organizes with invitees.
        static let statusEvents: [Event] = [
            Event(
                fields: fields(
                    "launch-retro", "Launch retro", start: at(10, 15), attendees: true, alarms: true),
                invitees: ["Cameron", "Jon"], alarms: [.relative(-900)]),
            Event(
                fields: fields(
                    "board-prep", "Board prep", calendar: "team", start: at(8, 9), minutes: 60, attendees: true),
                organizer: "Cameron", invitees: ["Cameron", "Jon"], reply: .accepted),
            Event(
                fields: fields(
                    "offsite-planning", "Offsite planning", calendar: "team", start: at(9, 11), minutes: 45,
                    attendees: true),
                organizer: "Cameron", invitees: ["Jon", "Cameron"], reply: .declined),
        ]

        /// The rest of task 14.1's shapes: a detached occurrence of the weekly standup, a single-day all-day event,
        /// a timed event across midnight, an event in London time, a floating-time event, long notes, many
        /// invitees, a tall block and an event in Sunday's leading column.
        static let moreEvents: [Event] = [
            Event(
                fields: fields(
                    "standup-moved", "Standup (moved)", start: at(10, 10), minutes: 15, repeats: true, detached: true)),
            Event(fields: fields("rent", "Pay rent", calendar: "home", start: at(10), allDay: true)),
            Event(
                fields: fields(
                    "red-eye", "Red-eye to New York", calendar: "home", start: at(10, 22), minutes: 9 * 60,
                    location: "SFO Terminal 2")),
            Event(
                fields: fields(
                    "london-call", "Call with the London office", start: at(8, 8), minutes: 30,
                    timeZone: TimeZone(identifier: "Europe/London"))),
            Event(fields: fields("yoga", "Yoga", calendar: "home", start: at(8, 7), minutes: 60, timeZone: .some(nil))),
            Event(
                fields: fields("research", "Research readout", start: at(11, 13), minutes: 60, notes: true),
                notes: longNotes),
            Event(
                fields: fields(
                    "all-hands", "All hands", calendar: "team", start: at(11, 15), minutes: 60, attendees: true),
                organizer: "Cameron", invitees: manyInvitees, reply: .accepted),
            Event(
                fields: fields(
                    "workshop", "Calendar design workshop", start: at(10, 13), minutes: 3 * 60,
                    location: "Studio 4")),
            Event(fields: fields("brunch", "Brunch with the Parks", calendar: "family", start: at(6, 11), minutes: 90)),
        ]

        /// The finished standup, recorded with two notes that link to it, and the design review recording now.
        static let eventLinks: [String: CalendarEventLinks] = [
            "standup": CalendarEventLinks(
                meetings: [
                    .init(id: "meeting-standup", startedAt: at(7, 9, 31), state: .done, durationMs: 14 * 60_000)
                ],
                notes: [
                    .init(id: "note-followups", title: "Standup follow-ups"),
                    .init(id: "note-launch", title: "Launch plan with Jon"),
                ]),
            // Joined early, and it has a call link: Join and Open Meeting side by side.
            "customer-call": CalendarEventLinks(
                meetings: [.init(id: "meeting-call", startedAt: at(7, 14, 17), state: .recording, durationMs: nil)]),
        ]

        static let longNotes = """
            Agenda
            1. What we heard in twelve interviews about switching calendars.
            2. Where people lost their place: swiping weeks, finding today, and hidden calendars.
            3. The three moments people called magic: the now line, the day ledger and the dictation ticks.
            4. Open questions for the editing change: invitations, repeating events and Undo.

            Bring the clips you want to play. We will keep the readout to forty minutes and leave twenty for questions.
            """

        static let manyInvitees = [
            "Cameron", "Jon", "Guest 1", "Guest 2", "Guest 3", "Guest 4", "Guest 5",
            "Guest 6", "Guest 7", "Guest 8", "Guest 9", "Guest 10",
        ]

        /// Extra all-day events on Monday, so the all-day strip folds into "+N more" and opens with Show Less.
        static let allDayEvents: [Event] = [
            Event(fields: fields("pto-alex", "Cameron out of office", calendar: "team", start: at(7), allDay: true)),
            Event(fields: fields("deadline", "Grant deadline", start: at(7), allDay: true)),
            Event(fields: fields("trip", "Trip to Tahoe", calendar: "family", start: at(7), allDay: true, days: 3)),
        ]

        /// Dictations on Monday: a cluster of three in the morning and two on their own.
        static var dictations: [CalendarHaloItem] {
            let words = [
                (9, 2, "Remind me to send the deck to Jon before the review."),
                (9, 5, "Add a note about the pricing page copy."),
                (9, 11, "Draft a reply to Jon about Thursday."),
                (11, 40, "Notes for the hiring sync: two candidates for the design role."),
                (13, 12, "Pick up the dry cleaning on the way home."),
            ]
            return words.enumerated().map { index, item in
                let start = at(7, item.0, item.1)
                return CalendarHaloItem(
                    id: "fixture-dictation-\(index)", kind: .dictation, start: start, end: start.addingTimeInterval(20),
                    title: item.2, audioMilliseconds: 20_000, hasCopyText: true)
            }
        }
    }

    /// The main window on the Calendar section over the fixture (D37): Halo's real section and views, the default
    /// router over a workspace that opens nothing, a fixed clock and settings in a suite-named defaults domain.
    @MainActor enum CalendarSectionSnapshot {
        struct Options {
            var view: CalendarViewKind = .week
            var authorization: CalendarAccessState = .fullAccess
            var failsFetch = false
            var events: [CalendarFixtureBackend.Event] = CalendarSnapshotData.events
            var listening = false
            var hiddenCalendars: Set<String> = []
            var settings: (inout CalendarSettings) -> Void = { _ in }
            /// A D36 tip already showing.
            var notice: LibraryNotice? = nil
            /// The fixed clock's time; the period contains `showing`, else this.
            var now: Date = CalendarSnapshotData.now
            var showing: Date? = nil
            /// Seconds every fetch blocks the store's queue, so the 300 ms loading skeleton shows.
            var stallsFetch: TimeInterval = 0
            /// The window's toolbar search text.
            var query = ""
            /// Draws with Increase Contrast as an explicit input (D37), never by changing the Mac's setting.
            var increaseContrast = false
            /// Copy in a dictation popover confirms without writing the pasteboard (`calendar-popover-dictation-copied`).
            var confirmsCopy = false
            /// What Halo kept from an event, by the event's id (add-small-requests D1).
            var eventLinks: [String: CalendarEventLinks] = [:]
            /// Draws a build that may change calendars (add-calendar-editing 1.18), with changes allowed or not yet.
            var editing: Bool? = nil
        }

        private static var retained: [ObjectIdentifier: (MainWindowController, CalendarSection)] = [:]
        private static var backends: [ObjectIdentifier: CalendarFixtureBackend] = [:]
        private static var dictationSources: [ObjectIdentifier: CalendarFixtureSource] = [:]

        static func window(_ options: Options = Options()) -> NSWindow {
            let suite = "CalendarSectionSnapshot.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            var settings = CalendarSettings()
            options.settings(&settings)
            settings.editing = options.editing ?? false
            let store = CalendarSettingsStore(defaults: defaults)
            store.save(settings)
            let backend = CalendarFixtureBackend(
                authorization: options.authorization, failsFetch: options.failsFetch, events: options.events,
                stallSeconds: options.stallsFetch)
            let hidden = backend.calendarList.filter { options.hiddenCalendars.contains($0.id) }.map {
                HiddenCalendar(CalendarEventMapper.calendarInfo($0))
            }
            store.saveHiddenCalendars(Set(hidden))
            let library = LibraryWindowModel(store: nil, defaults: defaults, calendar: CalendarSnapshotData.calendar)
            library.state.select(.section(.calendar))
            library.state.lens.query = options.query
            let clock = CalendarFixedClock(now: options.now)
            let base = CalendarSnapshotData.calendar
            let calendar = settings.calendar(base: base)
            let dictations = CalendarFixtureSource(kind: .dictation, items: CalendarSnapshotData.dictations)
            let model = CalendarModel(
                service: CalendarService(store: CalendarStore(backend: backend)),
                period: CalendarSection.period(
                    options.view, containing: options.showing ?? clock.now, settings: settings, calendar: calendar),
                haloSources: [dictations],
                accessibility: { [contrast = options.increaseContrast] in
                    CalendarAccessibility(reduceMotion: false, increaseContrast: contrast)
                })
            let eventLinks = options.eventLinks
            model.readEventLinks = { eventLinks[$0.key.itemID] ?? CalendarEventLinks() }
            let listening = options.listening
            let router = CalendarDefaultRouter(workspace: CalendarFixtureWorkspace(), library: library)
            let section = CalendarSection(
                model: model, settingsStore: store, clock: clock,
                router: options.confirmsCopy ? CalendarSnapshotCopyRouter(base: router) : router,
                datePicker: SharedCalendarDatePickerProvider(calendar: calendar, now: clock.now), calendar: base,
                dictationState: { listening ? .listening(.pushToTalk, sessionID: UUID()) : .idle })
            if options.editing != nil {
                section.isEditingAvailable = { true }
                router.deleteEvent = { [weak section] in section?.deleteEvent($0) }
                router.editEvent = { [weak section] in section?.editEvent($0) }
                router.duplicateEvent = { [weak section] in section?.duplicateEvent($0) }
            }
            library.host.calendarCommand = { [weak section] command in section?.perform(command) }
            section.onSubtitle = { [weak library] subtitle in library?.state.ownerSubtitles[.calendar] = subtitle }
            section.onSearchSubtitle = { [weak library] subtitle in
                library?.state.ownerSearchSubtitles[.calendar] = subtitle
            }
            section.showNotice = { [weak library] notice in library?.state.notice = notice }
            if let notice = options.notice { library.state.notice = notice }
            let controller = MainWindowController(model: library, calendar: section)
            let window = controller.window
            retained[ObjectIdentifier(window)] = (controller, section)
            backends[ObjectIdentifier(window)] = backend
            dictationSources[ObjectIdentifier(window)] = dictations
            return window
        }

        static func section(of window: NSWindow) -> CalendarSection? { retained[ObjectIdentifier(window)]?.1 }

        /// Settings on its Calendar pane over a fixture section, with `authorization` for the access row.
        static func settingsWindow(authorization: CalendarAccessState = .fullAccess, editing: Bool? = nil) -> NSWindow {
            let main = window(Options(authorization: authorization, editing: editing))
            guard let section = section(of: main) else { return main }
            let settings = SettingsFixtures.calendarAndAskWindow(calendar: section)
            retained[ObjectIdentifier(settings)] = retained[ObjectIdentifier(main)]
            return settings
        }

        /// Waits, up to 10 s, until the fixture's first fetch is drawn: the snapshot run shows the window before the
        /// store has read under load.
        static func loaded(_ window: NSWindow) async throws -> CalendarSection {
            guard let section = section(of: window) else { throw CalendarSnapshotError.missingObject }
            for _ in 0..<100 where section.model.occurrences.isEmpty {
                try await Task.sleep(for: .milliseconds(100))
            }
            // One more layout pass, so the blocks' anchors are registered.
            try await Task.sleep(for: .milliseconds(200))
            return section
        }

        /// Selects the fixture event `itemID` and opens its details as ⌘I does; the cleanup closes them.
        static func openEvent(_ itemID: String) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                _ = try await loaded(window)
                guard let section = section(of: window),
                    let key = section.model.occurrences.keys.first(where: { $0.itemID == itemID })
                else { throw CalendarSnapshotError.missingObject }
                section.model.selection = .event(key)
                try await openDetails(of: .event(key), in: section)
                return { section.popovers.dismissEventImmediately() }
            }
        }

        /// Opens the event editor or a question before a change (add-calendar-editing 1.18), then sets what the entry
        /// shows; the cleanup answers Cancel and closes the editor. Nothing is written: the fixture cannot save.
        static func editing(
            _ open: @escaping @MainActor (CalendarSection) -> Void,
            then change: @escaping @MainActor (CalendarEventEditorModel) -> Void = { _ in }
        ) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let section = try await loaded(window)
                open(section)
                for _ in 0..<50 where !section.showsSheet || section.editor?.isLoadingDetail == true {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard section.showsSheet else { throw CalendarSnapshotError.popoverNotOpened }
                if let editor = section.editor { change(editor) }
                return {
                    section.writer.answer(.cancel)
                    section.closeEditor()
                }
            }
        }

        /// The last drawn occurrence of `itemID`, so a repeating event asks about "All Future Events".
        static func key(_ itemID: String, in section: CalendarSection) -> OccurrenceKey {
            section.model.occurrences.values.filter { $0.key.itemID == itemID }.max { $0.start < $1.start }?.key
                ?? OccurrenceKey(itemID: itemID, instance: .single)
        }

        /// Asks for the selection's details as ⌘I does until its popover is open, for up to 5 s, and throws when it
        /// never opens. ⌘I does nothing until the selection's block, pill or tick is drawn and visible in the window
        /// (its anchor), which can trail the first fetch on a busy Mac; a request that did nothing used to surface
        /// only at the capture, as a missing child window after every retry.
        private static func openDetails(of target: CalendarObjectKey, in section: CalendarSection) async throws {
            for _ in 0..<50 {
                if section.model.openPopover == target { return }
                if section.model.openPopover == nil { section.getEventInfo() }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw CalendarSnapshotError.popoverNotOpened
        }

        /// Opens the fixture event `itemID`, then changes the fixture's calendar as another app would and refreshes,
        /// so the open popover draws D14's state for that change.
        static func openEvent(
            _ itemID: String, thenElsewhere change: @escaping @MainActor (CalendarFixtureBackend) -> Void
        ) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let close = try await openEvent(itemID)(window)
                guard let section = section(of: window), let backend = backends[ObjectIdentifier(window)] else {
                    throw CalendarSnapshotError.missingObject
                }
                change(backend)
                section.model.service.refreshCommand()
                return close
            }
        }

        /// Opens the dictation tick `id` as ⌘I does.
        static func openDictation(_ id: String) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let section = try await loaded(window)
                section.model.selection = .halo(.dictation, id)
                try await openDetails(of: .halo(.dictation, id), in: section)
                return { section.popovers.dismissEventImmediately() }
            }
        }

        /// Sets state a user reaches by clicking (a selection, the slot cursor, the open all-day strip) once the
        /// fixture's events are drawn; nothing to clean up.
        static func apply(
            _ change: @escaping @MainActor (CalendarSection) -> Void
        ) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                change(try await loaded(window))
                return {}
            }
        }

        /// Selects the fixture event `itemID`.
        static func select(_ itemID: String) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                _ = try await loaded(window)
                guard let section = section(of: window),
                    let key = section.model.occurrences.keys.first(where: { $0.itemID == itemID })
                else { throw CalendarSnapshotError.missingObject }
                section.model.selection = .event(key)
                return {}
            }
        }

        /// Opens the "+N more" overflow that holds the fixture event `itemID` at its own anchor, as its click does (D16,
        /// task 14.3). With `choose`, it then pushes that event's details as a click on its row does; with `change`,
        /// it changes the fixture's calendar as another app would and refreshes, so the open list follows it.
        static func openOverflow(
            holding itemID: String, choose: Bool = false,
            thenElsewhere change: (@MainActor (CalendarFixtureBackend) -> Void)? = nil
        ) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let section = try await loaded(window)
                guard
                    let (key, open) = section.popovers.overflowOpeners.first(where: { $0.key.itemID == itemID })
                else { throw CalendarSnapshotError.missingObject }
                open()
                if choose {
                    try await Task.sleep(for: .milliseconds(300))
                    guard let pick = section.popovers.fixtureOverflowChoose else {
                        throw CalendarSnapshotError.missingObject
                    }
                    pick(key)
                }
                if let change, let backend = backends[ObjectIdentifier(window)] {
                    try await Task.sleep(for: .milliseconds(300))
                    change(backend)
                    section.model.service.refreshCommand()
                }
                return { section.popovers.dismissEventImmediately() }
            }
        }

        /// Opens `open`, then presses the popover's native button titled `title` as a click does (Show More, Copy).
        static func pressing(
            _ title: String, after open: @escaping @MainActor (NSWindow) async throws -> (@MainActor () -> Void)
        ) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let close = try await open(window)
                for _ in 0..<30 {
                    if let button = (window.childWindows ?? []).compactMap(\.contentView).lazy
                        .compactMap({ button(titled: title, in: $0) }).first
                    {
                        button.performClick(nil)
                        return close
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                close()
                throw CalendarSnapshotError.missingObject
            }
        }

        private static func button(titled title: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title, !button.isHidden { return button }
            for subview in view.subviews {
                if let button = button(titled: title, in: subview) { return button }
            }
            return nil
        }

        /// Opens the dictation tick `id`, then deletes that dictation as Dictations would while the popover is open.
        static func openDictationThenDelete(_ id: String)
            -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void)
        {
            { window in
                let close = try await openDictation(id)(window)
                guard let section = section(of: window), let source = dictationSources[ObjectIdentifier(window)] else {
                    throw CalendarSnapshotError.missingObject
                }
                try await Task.sleep(for: .milliseconds(300))
                source.remove(id: id)
                await section.model.reloadHaloItems()
                return close
            }
        }

        /// Opens `open`, then moves keyboard focus once inside the popover as Tab does.
        static func tabbing(
            after open: @escaping @MainActor (NSWindow) async throws -> (@MainActor () -> Void)
        ) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let close = try await open(window)
                try await Task.sleep(for: .milliseconds(300))
                guard let popover = window.childWindows?.first else { throw CalendarSnapshotError.missingObject }
                popover.selectNextKeyView(nil)
                return close
            }
        }

        /// The pointer over the fixture event `itemID`'s block, through its own tracking view (D31 hover).
        static func hovering(_ itemID: String) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                _ = try await loaded(window)
                guard let content = window.contentView,
                    let view = hitViews(in: content).first(where: { $0.key?.itemID == itemID })
                else { throw CalendarSnapshotError.missingObject }
                view.hover?(true)
                return { view.hover?(false) }
            }
        }

        private static func hitViews(in view: NSView) -> [CalendarEventPointerView.HitView] {
            (view as? CalendarEventPointerView.HitView).map { [$0] } ?? view.subviews.flatMap { hitViews(in: $0) }
        }

        /// Week mid-swipe (D27): two fingers down and `columns` days dragged, not yet released, so the strip, its live
        /// title and the hover suppression show the gesture in flight.
        static func swiping(columns: CGFloat) -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void) {
            { window in
                let section = try await loaded(window)
                guard let grid = section.popovers.weekGrid else { throw CalendarSnapshotError.missingObject }
                let width = grid.configuration.columnWidth
                grid.handle(DayStripScrollSample(dx: -8, dy: 0, phase: .began))
                grid.handle(DayStripScrollSample(dx: -(columns * width - 8), dy: 0, phase: .changed))
                return { grid.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .ended)) }
            }
        }

        /// Opens the hidden-calendars popover, then shows `calendarID` again from it: the row stays, checked, until
        /// the popover closes (D18).
        static func openHiddenListShowing(_ calendarID: String)
            -> @MainActor (NSWindow) async throws -> (@MainActor () -> Void)
        {
            { window in
                let close = try await openHiddenList(in: window)
                guard let section = section(of: window) else { throw CalendarSnapshotError.missingObject }
                section.setHiddenCalendars(section.model.service.hidden.filter { $0.id != calendarID })
                return close
            }
        }

        /// Opens the hidden-calendars popover below the header's hidden button.
        static func openHiddenList(in window: NSWindow) async throws -> @MainActor () -> Void {
            let section = try await loaded(window)
            // The header draws the hidden button, which the list points at, once the fixture's calendars are read.
            for _ in 0..<20 where section.hiddenListRows == nil {
                section.showHiddenList()
                if section.hiddenListRows == nil { try await Task.sleep(for: .milliseconds(100)) }
            }
            return { section.dismissHiddenList() }
        }
    }

    /// The default router, except Copy in a dictation popover confirms without writing the pasteboard, so a snapshot
    /// run never touches the clipboard (`calendar-popover-dictation-copied`).
    final class CalendarSnapshotCopyRouter: CalendarLinkRouter {
        private let base: any CalendarLinkRouter

        init(base: any CalendarLinkRouter) {
            self.base = base
        }

        func availability(_ action: CalendarAction) -> CalendarActionAvailability { base.availability(action) }
        func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { base.isRecordIntentOn(key) }

        @discardableResult func perform(_ action: CalendarAction) async -> Bool {
            if case .copyDictation = action { return true }
            return await base.perform(action)
        }
    }

    enum CalendarSnapshotError: Error {
        case missingObject
        /// The details popover of the selected event or dictation did not open (`openDetails`).
        case popoverNotOpened
    }
#endif
