import AppKit
import SwiftUI

/// Timeline (improve-timeline D2 to D11): the library's items as a chronological rail in one `List` with native
/// selection, arrow keys, Return and type-select. Older days sit above, the list opens with the now line centered and
/// loads older pages as the user scrolls up. Day headers are plain rows (not floating section headers, which would
/// draw a band); Home's header and the Lens bar are one pinned inset on opaque `ground`. Named so SwiftUI's
/// `TimelineView` stays visible inside HaloUI.
struct LibraryTimelineView: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool

    /// Which entries are on screen, kept out of the window state so scrolling never rebuilds the rail (D3).
    @State private var viewport = RailViewport()
    /// False until the opening scroll has applied: the list draws nothing and pages nothing until then (D2).
    @State private var positioned = false
    /// Draw-in delays by row id for the rows of this visit (D8); empty once they have drawn.
    @State private var drawIn: [String: TimeInterval] = [:]
    /// The list's visible area in window coordinates, under the top inset.
    @State private var visibleArea: CGRect = .zero
    @State private var nowHeight: CGFloat = 0
    /// The latest opening scroll; a newer one cancels its remaining scrolls and draw-in.
    @State private var positionTask: Task<Void, Never>?
    @AccessibilityFocusState private var nowFocused: Bool

    var body: some View {
        let rail = state.timelineRail
        let nowLinked = Self.nowLinksAbove(rail)
        ScrollViewReader { proxy in
            List(selection: $state.selection) {
                ForEach(rail.entries) { entry in
                    row(entry, nowLinked: nowLinked)
                        .onAppear { appeared(entry.id) }
                }
            }
            .background(
                ScrollViewLocator { scrollView in
                    // A native table gap leaves a break even when both cell segments reach their row edges.
                    if let table = scrollView.documentView as? NSTableView, table.intercellSpacing.height != 0 {
                        table.intercellSpacing.height = 0
                    }
                    viewport.scrollView = scrollView
                }
            )
            // The offset and the content height: rows added or removed move the now line without a scroll.
            .onScrollGeometryChange(for: [CGFloat].self) {
                [$0.contentOffset.y, $0.contentSize.height]
            } action: { _, _ in
                viewport.updatePinnedDay(in: state.timelineRail)
                viewport.updateNow(in: state.timelineRail)
            }
            .opacity(positioned ? 1 : 0)
            .libraryListChrome()
            // The list's frame is already the readable area: `safeAreaInset` below insets it by Home's header and
            // the Lens bar, and the toolbar's safe area is outside it, though its safe area reports the same top
            // again. Subtracting that top as well put the center 71 pt low (snapshot review).
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .global)
            } action: {
                visibleArea = $0
            }
            .overlay(alignment: .top) {
                PinnedDayOverlay(viewport: viewport, positioned: positioned)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let header = state.homeHeader {
                        HomeHeaderRow(header: header)
                        if state.offersWordCalibration { TeachWordsOfferRow(actions: actions) }
                    }
                    RailLensBar(state: $state, viewport: viewport)
                }
                .background(HaloTokens.Color.ground.color)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                RowMenu(ids: ids, state: $state, actions: actions, canOpen: canOpen)
            } primaryAction: { ids in
                openFirst(ids, state: &state, canOpen: canOpen)
            }
            .onCopyCommand(perform: copySelectionCommand(state: $state, actions: actions))
            .onMoveCommand(
                perform: state.selection.isEmpty
                    ? { direction in
                        guard direction == .up || direction == .down else { return }
                        selectLatest(proxy)
                    } : nil
            )
            .onChange(of: state.selection) { old, new in arrowFromEmpty(old: old, new: new, proxy: proxy) }
            .onAppear { position(proxy, visit: !positioned) }
            .onDisappear {
                recordTop()
                viewport.cancelPaging()
            }
            // The rows may report disappearing before the list does, so the top is also recorded as an item opens.
            // Back to a list that stayed positioned under the item finds it where it was, so the recorded entry is
            // used up; a list built again uses it in `position` (D2).
            .onChange(of: state.path.isEmpty) { _, empty in
                if !empty {
                    recordTop()
                } else if positioned, state.timelineTopID != nil {
                    state.timelineTopID = nil
                }
            }
            .onChange(of: RailFilter(state: state)) { old, new in
                reposition(proxy, visit: old.destination != new.destination)
            }
            .onChange(of: state.scrollToNowRequest) { scrollToNow(proxy) }
            .onChange(of: state.railRevision) { railChanged(proxy) }
        }
    }

    // MARK: Rows

    @ViewBuilder private func row(_ entry: RailEntry, nowLinked: Bool) -> some View {
        switch entry.kind {
        case .day(let header, let date, _):
            DayHeaderRow(header: header, date: date)
                .selectionDisabled()
        case .row(let row, let cell):
            let open = libraryRowOpen(row.id, state: $state, canOpen: canOpen)
            TimelineRowView(
                time: row.time, title: AttributedString(row.title),
                caption: row.caption.isEmpty ? nil : .text(row.caption), ledger: row.ledger,
                copied: state.copied.contains(row.id), label: row.accessibilityLabel,
                // A meeting's final pass draws the Writing motion (add-meeting-capture D15).
                transcribing: row.isWriting, copy: copyAction(row.hasCopyText, id: row.itemID, actions: actions),
                rail: cell, arriving: row.kind == .dictation && state.arrivals.contains(row.itemID),
                drawInDelay: drawIn[row.id], reduceMotion: state.reduceMotion, open: open
            )
            .ledgerRow(selected: state.selection.contains(row.id), open: open)
            .tag(row.id)
            .draggable(row.id)
        case .gap:
            RailGapRow(text: entry.gapText ?? "")
        case .now(let date):
            RailNowRow(
                time: LibraryFormat.time(date, calendar: state.calendar), live: state.isLive, linksAbove: nowLinked
            )
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                nowHeight = $0
            }
            .accessibilityFocused($nowFocused)
            // Outermost, or the list does not see them through the modifiers above. The row carries its content
            // inset itself, as `TimelineRowView` does, so both draw the time and the rail from one x.
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        case .runway:
            RailRunwayRow(height: max(0, visibleArea.height / 2 - nowHeight / 2))
        }
    }

    /// The now line continues the rail when the entry above it is a row or a gap of today (D4, D6).
    private static func nowLinksAbove(_ rail: TimelineRail) -> Bool {
        guard let index = rail.entries.firstIndex(where: { $0.id == RailEntry.nowID }), index > 0 else {
            return false
        }
        if case .day = rail.entries[index - 1].kind { return false }
        return true
    }

    // MARK: Position (D2, D3)

    /// Scrolls to the opening position after the first layout, then shows the list: the entry recorded before an
    /// item opened (Back), just under the pinned day, else the now line centered, else the newest rows at the bottom
    /// (a range in the past). `visit` draws in the rows this visit brings (D8); Back never draws in. The recorded
    /// entry is used once, so a later visit opens at now.
    private func position(_ proxy: ScrollViewProxy, visit: Bool) {
        viewport.cancelPaging()
        positionTask?.cancel()
        positionTask = Task { @MainActor in
            let rail = state.timelineRail
            let restore = state.timelineTopID.flatMap { id in rail.entries.contains { $0.id == id } ? id : nil }
            await Self.applyOpeningScroll {
                withTransaction(Self.still) {
                    if let restore {
                        proxy.scrollTo(restore, anchor: .top)
                    } else if rail.containsNow {
                        proxy.scrollTo(RailEntry.nowID, anchor: .center)
                    } else if let last = rail.entries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            guard !Task.isCancelled else { return }
            // `.top` puts the row under the pinned day, which covers the band below the Lens bar (D7).
            if let restore { viewport.place(restore, underPinnedBandIn: rail) }
            viewport.updatePinnedDay(in: rail)
            let rows = visibleItemRows(in: rail)
            let delays = visit && restore == nil ? drawInDelays(rows) : [:]
            drawIn = delays
            positioned = true
            if state.timelineTopID != nil { state.timelineTopID = nil }
            viewport.updateNow(in: rail)
            markSeen(rows)
            if restore == nil && rail.containsNow { nowFocused = true }
            if !delays.isEmpty {
                try? await Task.sleep(for: .seconds(RailMotion.bound))
                guard !Task.isCancelled else { return }
                drawIn = [:]
            }
        }
    }

    /// The first scroll lays out the rows it passes at their real heights, so the second lands exactly (K3).
    static func applyOpeningScroll(_ scroll: () -> Void) async {
        for _ in 0..<2 {
            guard !Task.isCancelled else { return }
            scroll()
            // Let the scroll apply before any row shows or pages.
            await Task.yield()
        }
    }

    /// A new destination, Lens or kinds: hide the list again and open the new rail at its opening position.
    private func reposition(_ proxy: ScrollViewProxy, visit: Bool) {
        positioned = false
        drawIn = [:]
        position(proxy, visit: visit)
    }

    /// Now and Scroll to Now (D9): the now line back to the center, with `snap` or at once with Reduce Motion, and
    /// VoiceOver focus on it.
    private func scrollToNow(_ proxy: ScrollViewProxy) {
        guard state.timelineRail.containsNow else { return }
        viewport.cancelPaging()
        withAnimation(state.reduceMotion ? nil : .snappy(duration: HaloTokens.Motion.snap)) {
            proxy.scrollTo(RailEntry.nowID, anchor: .center)
        }
        nowFocused = true
    }

    /// Prefetch (D3): an entry within 20 of the page's first appearing after the list is positioned adds the next
    /// older page. The entry at the top of the readable area keeps its place: as the table takes the new rows (over
    /// a few frames, its row heights settling) the offset follows that entry's row (K1). `scrollTo` cannot do this,
    /// as it places a whole row at an edge, and the row at the top is usually partly scrolled away.
    private func appeared(_ id: String) {
        let rail = state.timelineRail
        guard positioned, !viewport.paging, rail.hasOlder,
            rail.entries.prefix(Self.prefetchDistance).contains(where: { $0.id == id })
        else { return }
        let anchor = viewport.readingAnchor(in: rail)
        viewport.pagingTask = Task { @MainActor in
            if let anchor { await keep(anchor) }
            if !Task.isCancelled { viewport.pagingTask = nil }
        }
        withTransaction(Self.still) { state.loadOlderTimeline() }
    }

    /// Moves the offset by as much as the anchor's row moves in the table (the rows added above it, their heights
    /// settling), until the row has held still for 60 ms with every row in the clip measured. Only that movement is
    /// corrected, never an absolute target, so a scroll the user makes meanwhile is kept.
    private func keep(_ anchor: RailViewport.Anchor) async {
        let clip = anchor.scrollView.contentView
        await Self.keepPagingAnchor(rowTop: anchor.rowTop) {
            let entries = state.timelineRail.entries
            guard anchor.table.numberOfRows == entries.count,
                let index = entries.firstIndex(where: { $0.id == anchor.id })
            else { return nil }
            return anchor.table.rect(ofRow: index).minY
        } measured: {
            RailViewport.rowsMeasured(in: anchor.table)
        } scrollBy: { delta in
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
            anchor.scrollView.reflectScrolledClipView(clip)
        }
    }

    /// The paging correction (K1). `measure` is the anchor row's top in the table, nil until the table holds the new
    /// page; `measured` is whether every row in the clip has its real height. A correction scrolls rows into the clip
    /// (the band under the toolbar and the Lens bar) whose heights are still estimates; the table measures them during
    /// the scroll or on a later layout pass, and either moves the anchor again. So the row counts as still only while
    /// those rows are measured, and a move during the scroll is followed before the frame draws. A wall-clock quiet
    /// period alone ended too early when that pass came late, and so did a cap of 100 polls that also counted the
    /// polls before the page arrived; either left a one-row jump (issue #219).
    static func keepPagingAnchor(
        rowTop: CGFloat, now: () -> ContinuousClock.Instant = { ContinuousClock.now }, measure: () -> CGFloat?,
        measured: () -> Bool, scrollBy: (CGFloat) -> Void
    ) async {
        var rowTop = rowTop
        var steady = 0
        // The page can take seconds to reach the table on a slow Mac (about 2 s on the canary's VM). Once it has, the
        // loop gives up a while after the last move, so a list that never settles (a hidden window) still ends paging.
        var patience = pageWait
        var last = now()
        var holdsPage = false
        while patience > .zero, steady < 15 {
            do {
                try await Task.sleep(for: .milliseconds(4))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            // A busy main thread (opening a large library) lays out the table no sooner than it runs this loop, so a
            // late read spends one frame of patience, not the whole wait.
            let read = now()
            patience -= min(read - last, pagingFrame)
            last = read
            guard var top = measure() else { continue }
            if !holdsPage {
                holdsPage = true
                patience = pagingPatience
            }
            guard abs(top - rowTop) > 0.5 else {
                steady = measured() ? steady + 1 : 0
                continue
            }
            steady = 0
            patience = pagingPatience
            var corrections = 0
            while abs(top - rowTop) > 0.5, corrections < 4, !Task.isCancelled {
                scrollBy(top - rowTop)
                rowTop = top
                corrections += 1
                guard let next = measure() else { break }
                top = next
            }
        }
    }

    /// How long paging waits for the table to take the page.
    static let pageWait: Duration = .seconds(10)
    /// How long paging keeps correcting after the anchor last moved while the rows on screen stay unmeasured.
    static let pagingPatience: Duration = .seconds(2)
    /// The most patience one read spends.
    static let pagingFrame: Duration = .milliseconds(16)

    /// A rebuild (an arrival, a reload, the clock): while the now line is on screen it stays where it was, the way a
    /// log follows its tail (D2); off screen, nothing moves. The rows the user has now seen do not draw in on the
    /// next visit (D8).
    private func railChanged(_ proxy: ScrollViewProxy) {
        guard positioned else { return }
        viewport.updatePinnedDay(in: state.timelineRail)
        // Where the now line was before this rebuild, kept as the list scrolls.
        if !viewport.paging, state.timelineRail.containsNow, let place = viewport.nowPlace {
            withTransaction(Self.still) {
                proxy.scrollTo(RailEntry.nowID, anchor: UnitPoint(x: 0, y: place))
            }
        }
        markSeen(visibleItemRows(in: state.timelineRail))
    }

    /// Opening an item records the first entry fully under the pinned day, so Back returns there (D2).
    private func recordTop() {
        guard !state.path.isEmpty, let top = viewport.entryUnderPinnedBand(in: state.timelineRail) else { return }
        state.timelineTopID = top
    }

    // MARK: Draw-in (D8)

    private func visibleItemRows(in rail: TimelineRail) -> [TimelineRow] {
        RailMotion.visitRows(in: viewport.visibleEntries(in: rail), now: rail.containsNow ? state.now : nil)
    }

    /// Stagger the visible rows that have not yet been seen, nearest first.
    private func drawInDelays(_ rows: [TimelineRow]) -> [String: TimeInterval] {
        let fresh = rows.filter { RailMotion.drawsIn(createdAt: $0.createdAt, seenThrough: state.railSeenThrough) }
        let delays = RailMotion.drawInDelays(visibleCount: fresh.count, reduceMotion: state.reduceMotion)
        return Dictionary(zip(fresh.map(\.id), delays), uniquingKeysWith: { first, _ in first })
    }

    /// An item outside the readable area has not been drawn.
    private func markSeen(_ rows: [TimelineRow]) {
        guard let newest = rows.lazy.map(\.createdAt).max(), newest > (state.railSeenThrough ?? .distantPast) else {
            return
        }
        state.railSeenThrough = newest
    }

    // MARK: Keyboard anchor (D11, K7)

    /// The newest row at or before now (the last row when there is no now line).
    private static func latestRowID(_ rail: TimelineRail) -> String? {
        var latest: String?
        for entry in rail.entries {
            if entry.id == RailEntry.nowID { break }
            if case .row = entry.kind { latest = entry.id }
        }
        return latest
    }

    /// With no selection, the first Up or Down arrow selects the newest row at or before now.
    private func selectLatest(_ proxy: ScrollViewProxy) {
        guard state.selection.isEmpty, let latest = Self.latestRowID(state.timelineRail) else { return }
        state.selection = [latest]
        proxy.scrollTo(latest)
    }

    /// The table may take the arrow itself and select its first row; an arrow from an empty selection selects the
    /// newest row at or before now instead (K7).
    private func arrowFromEmpty(old: Set<String>, new: Set<String>, proxy: ScrollViewProxy) {
        guard old.isEmpty, new.count == 1, let event = NSApp.currentEvent, event.type == .keyDown,
            Self.arrowKeys.contains(event.keyCode), let latest = Self.latestRowID(state.timelineRail),
            new != [latest]
        else { return }
        state.selection = [latest]
        proxy.scrollTo(latest)
    }

    /// Down and Up arrow key codes.
    private static let arrowKeys: Set<UInt16> = [125, 126]
    /// Entries from the page's first within which an appearing entry loads the next older page (D3).
    private static let prefetchDistance = 20

    /// A transaction with no animation, for scrolls that must not move what the user reads.
    private static var still: Transaction {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        return transaction
    }
}

/// The destination, Lens and kinds the rail is filtered by. A change opens the new rail at its opening position; a
/// new destination is a visit (D8), a Lens or kinds change draws nothing in.
private struct RailFilter: Equatable {
    let destination: LibraryDestination
    let range: DateInterval?
    let tags: Set<String>
    let kinds: Set<ItemKind>

    init(state: LibraryWindowState) {
        let lens = state.effectiveLens
        destination = state.destination
        range = lens.range
        tags = lens.tagPaths
        kinds = state.currentKinds
    }
}

/// What the Timeline knows about its scroll position, outside the window state. Bodies read only the pinned day and
/// whether now is on screen, so scrolling redraws the overlay or the Lens bar, and only when one of them changes.
@MainActor @Observable final class RailViewport {
    /// The day pinned under the Lens bar (D7), set as the list scrolls.
    var pinnedDay: PinnedDay?
    /// The now line's rule is in the readable area (D9): the Lens bar's Now hides meanwhile. Written only on a
    /// change, so scrolling redraws the Lens bar only when it flips.
    var nowOnScreen = false

    struct PinnedDay: Equatable {
        let header: String
        let date: String
        /// How far the table insets each cell from its edges (half its intercell spacing), so the pinned day lines
        /// up with the header rows it stands for.
        let cellInset: CGFloat
    }
    /// While the now line's rule is in the readable area, its row's top as a share of the room the area leaves
    /// around the row (0 at the top edge, 1 at the bottom), the anchor that keeps it in place (D2); nil off screen.
    @ObservationIgnored var nowPlace: CGFloat?
    /// A page is loading: entries appearing meanwhile do not load another.
    @ObservationIgnored var pagingTask: Task<Void, Never>?
    var paging: Bool { pagingTask != nil }
    /// The list's scroll view, for the entry the user is reading (Back, K1).
    @ObservationIgnored weak var scrollView: NSScrollView?

    /// A new scroll destination owns the clip; no old page may correct its offset.
    func cancelPaging() {
        pagingTask?.cancel()
        pagingTask = nil
    }

    /// The entry at the top of the readable area (under the top inset) and where its row starts in the table. The
    /// list lays out rows past both edges, so `onAppear` cannot tell which entry that is.
    struct Anchor {
        let scrollView: NSScrollView
        let table: NSTableView
        let id: String
        let rowTop: CGFloat
    }

    /// The list's scroll view and table while the table holds `rail`'s rows, else nil.
    private func list(for rail: TimelineRail) -> (NSScrollView, NSTableView)? {
        guard let scrollView, let table = scrollView.documentView as? NSTableView,
            table.numberOfRows == rail.entries.count
        else { return nil }
        return (scrollView, table)
    }

    /// The top of the readable area in the table: the clip's top under the top inset.
    private static func readableTop(_ scrollView: NSScrollView) -> CGFloat {
        scrollView.contentView.bounds.minY + scrollView.contentInsets.top
    }

    /// Rows intersecting the readable area, excluding anything fully covered by the pinned day.
    func visibleEntries(in rail: TimelineRail) -> ArraySlice<RailEntry> {
        guard case (let scrollView, let table)? = list(for: rail) else { return [] }
        let clip = scrollView.contentView.bounds
        let top = Self.readableTop(scrollView) + (pinnedDay == nil ? 0 : Self.pinnedBand)
        let bottom = clip.maxY - scrollView.contentInsets.bottom
        guard top < bottom else { return [] }
        let visibleRect = CGRect(x: table.bounds.minX, y: top, width: table.bounds.width, height: bottom - top)
        let rows = table.rows(in: visibleRect)
        guard rows.length > 0, rail.entries.indices.contains(rows.lowerBound), rows.upperBound <= rail.entries.count
        else { return [] }
        return rail.entries[rows.lowerBound..<rows.upperBound]
    }

    /// The anchor for `rail` as the list is now drawn, or nil before the scroll view is found.
    func readingAnchor(in rail: TimelineRail) -> Anchor? {
        guard case (let scrollView, let table)? = list(for: rail) else { return nil }
        let row = table.row(at: CGPoint(x: table.bounds.midX, y: Self.readableTop(scrollView) + 1))
        guard rail.entries.indices.contains(row) else { return nil }
        return Anchor(
            scrollView: scrollView, table: table, id: rail.entries[row].id, rowTop: table.rect(ofRow: row).minY)
    }

    /// Every row in the table's visible rect, the readable area and the band under the top inset, has its row view,
    /// so its height is measured rather than estimated. The rows a scroll exposes get theirs during the scroll or on
    /// a later layout pass (K1).
    static func rowsMeasured(in table: NSTableView) -> Bool {
        let rows = table.rows(in: table.visibleRect)
        return (rows.lowerBound..<rows.upperBound).allSatisfy {
            table.rowView(atRow: $0, makeIfNecessary: false) != nil
        }
    }

    /// The first entry whose row starts below the pinned band: the row the user reads first, which Back restores
    /// (D2, D7).
    func entryUnderPinnedBand(in rail: TimelineRail) -> String? {
        guard case (let scrollView, let table)? = list(for: rail) else { return nil }
        let edge = Self.readableTop(scrollView) + Self.pinnedBand
        var row = table.row(at: CGPoint(x: table.bounds.midX, y: edge))
        guard row >= 0 else { return nil }
        if table.rect(ofRow: row).minY < edge - 0.5 { row += 1 }
        return rail.entries.indices.contains(row) ? rail.entries[row].id : nil
    }

    /// Scrolls so `id`'s row starts right under the pinned band, fully in view below the pinned day.
    func place(_ id: String, underPinnedBandIn rail: TimelineRail) {
        guard case (let scrollView, let table)? = list(for: rail),
            let index = rail.entries.firstIndex(where: { $0.id == id })
        else { return }
        let clip = scrollView.contentView
        let y = table.rect(ofRow: index).minY - scrollView.contentInsets.top - Self.pinnedBand
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Measures where the now line is (`nowPlace`, `nowOnScreen`) from the table, while it holds `rail`'s rows; a
    /// table between rails keeps the last measure, so a rebuild reads where now was before it. Called from the
    /// scroll action and after positioning, never from a body.
    func updateNow(in rail: TimelineRail) {
        guard case (let scrollView, let table)? = list(for: rail) else { return }
        var place: CGFloat?
        if let index = rail.entries.lastIndex(where: { $0.id == RailEntry.nowID }) {
            let top = Self.readableTop(scrollView)
            let insets = scrollView.contentInsets
            let height = scrollView.contentView.bounds.height - insets.top - insets.bottom
            let row = table.rect(ofRow: index)
            if height > row.height, row.midY >= top, row.midY <= top + height {
                place = (row.minY - top) / (height - row.height)
            }
        }
        nowPlace = place
        if nowOnScreen != (place != nil) { nowOnScreen = place != nil }
    }

    /// The height the pinned day covers under the top inset: the header's line and its padding.
    static let pinnedBand: CGFloat = 36

    /// Pins the day of the entry at the top of the readable area once its own header has scrolled under the top
    /// inset (D7). While a day header passes under the pinned band, nothing is pinned, so the overlay never covers
    /// a header half drawn. Called from the scroll action, never from a body, and writes only a change.
    func updatePinnedDay(in rail: TimelineRail) {
        var pinned: PinnedDay?
        if let anchor = readingAnchor(in: rail), !headerInBand(anchor, rail: rail),
            let day = rail.pinnedDay(visible: [anchor.id])
        {
            pinned = PinnedDay(
                header: day.header, date: day.date, cellInset: anchor.table.intercellSpacing.width / 2)
        }
        if pinned != pinnedDay { pinnedDay = pinned }
    }

    /// Whether a day header's row lies in the band the pinned day covers.
    private func headerInBand(_ anchor: Anchor, rail: TimelineRail) -> Bool {
        let top = Self.readableTop(anchor.scrollView)
        let rows = anchor.table.rows(
            in: CGRect(x: anchor.table.bounds.minX, y: top, width: anchor.table.bounds.width, height: Self.pinnedBand))
        return (rows.lowerBound..<rows.upperBound).contains { index in
            guard rail.entries.indices.contains(index), case .day = rail.entries[index].kind else { return false }
            return true
        }
    }
}

/// Finds the list's `NSScrollView`: the one whose table fills the frame this view is given as the list's background.
/// SwiftUI's `List` scrolls only to a row by id, so keeping the offset when rows are added above takes AppKit (K1).
private struct ScrollViewLocator: NSViewRepresentable {
    let found: @MainActor (NSScrollView) -> Void

    func makeNSView(context: Context) -> LocatorView { LocatorView(found: found) }

    func updateNSView(_ view: LocatorView, context: Context) {}

    final class LocatorView: NSView {
        let found: @MainActor (NSScrollView) -> Void

        init(found: @escaping @MainActor (NSScrollView) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // The list's table is in the window once this turn's layout has run.
            DispatchQueue.main.async { [weak self] in self?.locate() }
        }

        private func locate() {
            guard let content = window?.contentView else { return }
            let frame = convert(bounds, to: nil)
            var views = content.subviews
            while let view = views.popLast() {
                if let scrollView = view as? NSScrollView, scrollView.documentView is NSTableView,
                    // Both sides: the sidebar's list is as tall and touches this frame's leading edge.
                    scrollView.convert(scrollView.bounds, to: nil).insetBy(dx: -1, dy: -1).contains(frame)
                {
                    found(scrollView)
                    return
                }
                views += view.subviews
            }
        }
    }
}

// MARK: Rail pieces

/// The rail's geometry inside a ledger row (D6): the 16 pt column sits between the time gutter and the title, with
/// `Spacing.sm` on both sides.
enum RailGeometry {
    /// The rail's center from the row's leading content inset.
    static let centerX =
        HaloTokens.Layout.transcriptTimestampGutter + HaloTokens.Spacing.sm + HaloTokens.Layout.timelineRail / 2
    /// The title's leading edge from the row's leading content inset.
    static let titleLeading =
        HaloTokens.Layout.transcriptTimestampGutter + HaloTokens.Spacing.sm * 2 + HaloTokens.Layout.timelineRail
}

extension RailMark {
    /// The mark's height on the rail: where the segments above and below it end.
    var extent: CGFloat {
        self == .ring ? HaloTokens.Layout.timelineRing : HaloTokens.Layout.timelineMark
    }
}

extension RailMotion {
    /// DESIGN.md's enter curve (ease-out 0.2, 0, 0, 1).
    static func enter(duration: TimeInterval) -> Animation {
        .timingCurve(0.2, 0, 0, 1, duration: duration)
    }
}

/// The bounds of a row's rail column, so the row's background draws the segments to its mark.
struct RailMarkBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// A row's rail column: one line of the title's type (so its first baseline is the title's) with the mark centered
/// on it, in `ink2`, `onGraphite` on the focused selection. Hidden from VoiceOver; the row's label names its kind.
struct RailMarkColumn: View {
    let mark: RailMark
    let lineStyle: TypeStyle
    /// The mark is drawn; false while an arrival or draw-in has not reached it.
    let shown: Bool
    /// An arrival scales the mark in from 0.6.
    let scales: Bool

    var body: some View {
        Text(" ")
            .haloTextStyle(lineStyle)
            .hidden()
            .frame(width: HaloTokens.Layout.timelineRail)
            .anchorPreference(key: RailMarkBounds.self, value: .bounds) { $0 }
            .overlay {
                RailMarkShape(mark: mark)
                    .scaleEffect(shown || !scales ? 1 : 0.6)
                    .opacity(shown ? 1 : 0)
            }
            .accessibilityHidden(true)
    }
}

/// The mark by kind (D5): a filled dot, a filled square or a hollow ring.
struct RailMarkShape: View {
    let mark: RailMark

    var body: some View {
        let ink = RowInk(token: HaloTokens.Color.ink2)
        switch mark {
        case .dot:
            Circle().fill(ink)
                .frame(width: HaloTokens.Layout.timelineMark, height: HaloTokens.Layout.timelineMark)
        case .square:
            Rectangle().fill(ink)
                .frame(width: HaloTokens.Layout.timelineMark, height: HaloTokens.Layout.timelineMark)
        case .ring:
            Circle().strokeBorder(ink, lineWidth: 1.5)
                .frame(width: HaloTokens.Layout.timelineRing, height: HaloTokens.Layout.timelineRing)
        }
    }
}

/// The rail through one row: from the top edge to the mark and from the mark to the bottom edge, as one path so an
/// arrival can trim it from the top.
struct RailSegments: Shape {
    let x: CGFloat
    let markTop: CGFloat
    let markBottom: CGFloat
    let above: Bool
    let below: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if above {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: markTop))
        }
        if below {
            path.move(to: CGPoint(x: x, y: markBottom))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        return path
    }
}

/// More than two hours within a day (D10): an empty gutter, the rail dotted through the row, and "3 hours later" in
/// caption `ink3` at the title's edge. Not selectable; VoiceOver reads its text.
struct RailGapRow: View {
    let text: String

    var body: some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(HaloTokens.Color.ink3.color)
            .padding(.leading, RailGeometry.titleLeading)
            .padding(.vertical, HaloTokens.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RailSegments(x: RailGeometry.centerX, markTop: 0, markBottom: 0, above: false, below: true)
                    .stroke(HaloTokens.Color.ink3.color, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .accessibilityHidden(true)
            }
            .listRowInsets(LedgerInsets.row)
            .listRowSeparator(.hidden)
            .selectionDisabled()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// The now line (D4): a 1 pt rule across the ledger with the current time set on it in the gutter over a `ground`
/// knockout, `ink2` at rest and `goldInk` only while Halo is listening. The rail meets the rule when the last item
/// before now links down to it. VoiceOver reads "Now" with the time.
struct RailNowRow: View {
    let time: String
    let live: Bool
    let linksAbove: Bool

    /// The rule starts this far before the row's times, so a short dash leads into the time as on the ledger.
    private static let lead = HaloTokens.Spacing.md

    var body: some View {
        let ink = (live ? HaloTokens.Color.goldInk : HaloTokens.Color.ink2).color
        // The content inset (inside the row, as `TimelineRowView` pads) and the time gutter line up the time and the
        // rail with the item rows.
        Text(time)
            .haloTextStyle(HaloTokens.Typography.monoMeta)
            .monospacedDigit()
            .foregroundStyle(ink)
            .lineLimit(1)
            .fixedSize()
            .frame(width: HaloTokens.Layout.transcriptTimestampGutter, alignment: .trailing)
            .padding(.trailing, HaloTokens.Spacing.xs)
            .background(HaloTokens.Color.ground.color)
            .padding(.vertical, HaloTokens.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { proxy in
                    let mid = proxy.size.height / 2
                    Path { path in
                        path.move(to: CGPoint(x: -Self.lead, y: mid))
                        path.addLine(to: CGPoint(x: proxy.size.width, y: mid))
                    }
                    .stroke(ink, lineWidth: 1)
                    RailSegments(
                        x: RailGeometry.centerX, markTop: mid, markBottom: 0, above: linksAbove, below: false
                    )
                    .stroke(HaloTokens.Color.ink3.color, lineWidth: 1)
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, HaloTokens.Layout.contentInset)
            .selectionDisabled()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Now")
            .accessibilityValue(time)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// The empty space after the now line that lets it reach the center (D2): `ground`, not selectable, hidden from
/// VoiceOver.
struct RailRunwayRow: View {
    let height: CGFloat

    var body: some View {
        HaloTokens.Color.ground.color
            .frame(height: height)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .selectionDisabled()
            .accessibilityHidden(true)
    }
}

/// The Lens bar over the rail: it reads only whether the now line is on screen, so the flip redraws the bar alone
/// and never the list (D9).
private struct RailLensBar: View {
    @Binding var state: LibraryWindowState
    let viewport: RailViewport

    var body: some View {
        LensBar(state: $state, nowOnScreen: viewport.nowOnScreen)
    }
}

/// The day that owns the top row, pinned under the Lens bar once its own header has scrolled away (D7): an overlay
/// on opaque `ground` with a `rule` hairline below between the content insets, set where the list's header rows
/// set their words, so the inset's height never changes. Hidden from VoiceOver.
private struct PinnedDayOverlay: View {
    let viewport: RailViewport
    let positioned: Bool
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if positioned, let day = viewport.pinnedDay {
            let inset = HaloTokens.Layout.contentInset + day.cellInset
            DayHeaderLabel(header: day.header, date: day.date)
                .padding(.horizontal, inset)
                .padding(.vertical, HaloTokens.Spacing.sm)
                .frame(maxWidth: .infinity)
                .background(HaloTokens.Color.ground.color)
                .overlay(alignment: .bottom) {
                    HaloTokens.Color.rule.color.frame(height: 1 / max(1, displayScale))
                        .padding(.horizontal, inset)
                }
                .accessibilityHidden(true)
        }
    }
}
