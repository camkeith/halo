#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloUI
    import SwiftUI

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

        init(kind: CalendarHaloKind, items: [CalendarHaloItem]) {
            self.kind = kind
            all = items.filter { $0.kind == kind }
        }

        func items(in interval: DateInterval) async throws -> [CalendarHaloItem] {
            all.filter { $0.start < interval.end && ($0.end > interval.start || $0.start >= interval.start) }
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
#endif
