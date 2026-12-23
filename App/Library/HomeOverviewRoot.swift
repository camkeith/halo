import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Home's Overview over the live window (add-home-dashboard D4). It reads the window state, which already holds the
/// snapshot, the attention list and the clock; it streams the action items only while it is on screen; and it tells
/// the Calendar section that Home is a calendar surface, so today's events load and the now and next line keeps its
/// minutes. Nothing here starts a recording, asks for calendar access or runs a model.
struct HomeOverviewRoot: View {
    let library: LibraryWindowModel
    /// Nil in a build without meetings: Due and the live meeting are then absent, and the rest still draws.
    let store: LocalStore?
    let editor: MeetingSummaryEditor?
    let calendar: CalendarSection?
    /// Carries out a Needs attention row's button, from the same effects the notices use.
    let fix: @MainActor (AttentionItem.Fix) -> Void

    /// Nil until the store first answers, so the page goes back to its place only once its rows are there.
    @State private var actions: [ActionItemsViewState.Row]?
    @State private var mount = UUID()

    var body: some View {
        HomeOverviewView(
            state: Binding(get: { library.state }, set: { library.state = $0 }),
            overview: library.state.homeOverview(
                liveMeeting: liveMeeting, actions: actions ?? [], hasCalendarLine: calendarNowNext != nil),
            actions: library.makeActions(),
            perform: HomeOverviewActions(
                openMeeting: { id in library.state.open(.item(.meeting, id)) },
                openDue: { meeting, anchor in
                    // Silently: a click on Home must not start a recording aloud (D4).
                    library.meetingCitation = anchor.map { (meeting, $0, false) }
                    library.state.open(.item(.meeting, meeting))
                },
                setDueStatus: { id, status in
                    guard let editor else { return }
                    Task { await editor.apply(.setStatus(id: id, status)) }
                },
                showAllDue: { library.state.select(.section(.actionItems)) },
                fixAttention: { id in
                    guard let item = library.attention.first(where: { $0.id == id }) else { return }
                    fix(item.fix)
                },
                hideYesterday: { library.hideHomeYesterday() }),
            calendarLine: calendarNowNext
        )
        .modifier(HomeOverviewScroll(library: library, ready: actions != nil))
        .onAppear { calendar?.homeAppeared(mount) }
        .onDisappear { calendar?.homeDisappeared(mount) }
        // The library draws before the App opens meetings, so the store can arrive after the page did.
        .task(id: store.map(ObjectIdentifier.init)) { await stream() }
    }

    /// Only while Overview is on screen: the stream ends with the view (D4).
    private func stream() async {
        guard let store else {
            actions = []
            return
        }
        do {
            for try await next in try await store.observeActionItems() {
                actions = next.map(ActionItemsRow.make)
            }
        } catch {
            actions = []
        }
    }

    /// The meeting being recorded or paused, from the snapshot the window already holds.
    private var liveMeeting: HomeOverviewState.LiveMeeting? {
        guard
            let item = library.state.snapshot.meetings.first(where: {
                $0.meetingPhase == .recording || $0.meetingPhase == .paused
            })
        else { return nil }
        return HomeOverviewState.LiveMeeting(
            id: item.id, title: item.displayTitle, startedAt: item.createdAt,
            isPaused: item.meetingPhase == .paused)
    }

    /// The calendar's now and next line, only with full access and an event to name. Overview never prompts.
    static func nowNext(_ calendar: CalendarSection?) -> NowNext<OccurrenceKey>? {
        guard let calendar, calendar.model.service.access == .fullAccess, let line = calendar.nowNext,
            line.namesAnEvent
        else { return nil }
        return line
    }

    private var calendarNowNext: AnyView? {
        guard let calendar, let line = Self.nowNext(calendar) else { return nil }
        // Home scrolls, so the line wraps in full here (D4).
        return AnyView(
            CalendarNowNextLine(line: line, lineLimit: nil) { key in
                library.state.select(.section(.calendar))
                calendar.jump(to: key)
            })
    }
}

/// One action item record as a row, shared by Action items and Home's Due (add-home-dashboard D4).
enum ActionItemsRow {
    static func make(_ record: ActionItemRecord) -> ActionItemsViewState.Row {
        let day = record.meetingDate.formatted(.dateTime.month(.abbreviated).day())
        return .init(
            action: MeetingSummaryMapping.action(
                record.line,
                speakers: .init(
                    speakers: record.speakers.map(MeetingPageModel.speaker), callLabel: record.othersLabel,
                    inPerson: record.inPerson)),
            meetingID: record.meetingID,
            meeting: "\(record.meetingTitle ?? MeetingViewState.defaultTitle) \u{00B7} \(day)")
    }
}

/// Keeps the Overview's scroll offset in the window model, not in the view, so Back returns to the same place even
/// when SwiftUI rebuilt the root (add-home-dashboard D4). The offset is measured from the page's top, under the
/// toolbar, which is what `scrollTo(y:)` takes.
private struct HomeOverviewScroll: ViewModifier {
    let library: LibraryWindowModel
    /// The page has its rows: before that it can be too short to reach the kept place.
    let ready: Bool
    @State private var position = ScrollPosition()
    /// A new page reports an offset of 0 before it appears, which must not replace the kept place.
    @State private var restored = false

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y + $0.contentInsets.top
            } action: { _, offset in
                if restored { library.homeOverviewScroll = offset }
            }
            .onChange(of: ready, initial: true) {
                guard ready, !restored else { return }
                if library.homeOverviewScroll > 0 { position.scrollTo(y: library.homeOverviewScroll) }
                restored = true
            }
    }
}
