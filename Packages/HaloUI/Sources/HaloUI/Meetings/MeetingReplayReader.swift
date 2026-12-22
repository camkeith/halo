import AppKit
import Observation

/// Lets a meeting's transcript follow its playback (add-meeting-replay D2, D5). The player reports its position on
/// every frame, and the reader writes to the rows now on screen itself, so SwiftUI builds nothing while a call plays.
/// A frame's work is the lines being spoken, at most one on each side, however long the call is.
@MainActor @Observable public final class MeetingReplayReader {
    /// One transcript line on the recording's timeline.
    public struct Line: Equatable, Sendable {
        public var id: String
        public var startMilliseconds: Int
        public var endMilliseconds: Int

        public init(id: String, startMilliseconds: Int, endMilliseconds: Int) {
            self.id = id
            self.startMilliseconds = startMilliseconds
            self.endMilliseconds = endMilliseconds
        }
    }

    /// Where the page scrolls next.
    public struct Target: Equatable, Sendable {
        public var lineID: String
        /// A line taller than the page goes to the top of it; any other line to about a third.
        public var isTall: Bool
        /// The page comes back to a long line for the words spoken now, and not for its start.
        public var isReturn = false
        /// The same line can be asked for again.
        public var serial: Int
        /// A step toward a line SwiftUI's jump left unbuilt, in place of another jump.
        var isWalk = false
    }

    /// The meeting's audio is ready to play.
    public private(set) var isAvailable = false
    public private(set) var isPlaying = false
    /// Off once the person scrolls while the meeting plays.
    public private(set) var isFollowing = true
    /// The page scrolls when this changes.
    public private(set) var target: Target?
    /// Whether the page shows the transcript and not the summary. The page sets it; nothing scrolls while it is false.
    public var showsTranscript = false
    /// Counts the times a line left the page with the keyboard focus: the page takes the focus back.
    private(set) var focusRequests = 0
    /// The words spoken so far in a line; nil shows the whole line as spoken.
    @ObservationIgnored public var highlight: (_ lineID: String, _ seconds: Double) -> ReadingHighlight? = { _, _ in
        nil
    }
    /// Moves the playhead to a line, or to the word at `location` in it, and plays from there when `plays`.
    @ObservationIgnored public var play: (_ lineID: String, _ location: Int?, _ plays: Bool) -> Void = { _, _, _ in }
    @ObservationIgnored public var toggle: () -> Void = {}

    private struct Row {
        weak var view: ReadingTextView?
        /// What the view shows now; nil is the line at rest.
        var shown: ReadingHighlight?
    }

    /// SwiftUI can hold a second view for a line, hidden, and show either one later without an update.
    @ObservationIgnored private var rows: [String: [Row]] = [:]
    /// In start order.
    @ObservationIgnored private var lines: [Line] = []
    @ObservationIgnored private var indexes: [String: Int] = [:]
    @ObservationIgnored private var isEngaged = false
    @ObservationIgnored private var rate = 1.0
    @ObservationIgnored private var seeks = 0
    @ObservationIgnored private var seconds = 0.0
    /// How many lines have started, and which of them have not ended, at `seconds`.
    @ObservationIgnored private var started = 0
    @ObservationIgnored private var spoken: [Int] = []
    /// The position moved by more than playing on, or the lines changed: the next frame looks at every line once.
    @ObservationIgnored private var isStale = true
    /// The scroll view that holds the rows, its place and its size when last seen, and who hears it move.
    @ObservationIgnored private weak var scrollView: NSScrollView?
    @ObservationIgnored private var pageY: CGFloat = 0
    @ObservationIgnored private var pageSize = [CGFloat]()
    @ObservationIgnored private var pageObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var scrollObservers: [any NSObjectProtocol] = []
    /// Set after the page or its content got another width or height: what moves then is its content, not the person. It lasts
    /// 100 ms and then until a layout pass in which the page held still, so a stall that holds a layout back past the
    /// 100 ms does not end it before that layout moves the page.
    @ObservationIgnored private var layout: Task<Void, Never>?
    /// The page moved since the last layout pass began.
    @ObservationIgnored private var movedInPass = false
    /// A key that scrolls was pressed in this turn.
    @ObservationIgnored private var keyMove = false
    /// Where the reader's own scroll is going.
    @ObservationIgnored private var goal: CGFloat?
    /// The page goes to a line that had no view yet, and has not arrived.
    @ObservationIgnored private var isJumping = false
    @ObservationIgnored private var heldAt = -Double.infinity
    @ObservationIgnored private var lastTargetAt = -Double.infinity
    @ObservationIgnored private var tries = (lineID: "", count: 0)
    /// Steps toward a line that SwiftUI's jump left unbuilt.
    @ObservationIgnored private var walks = 0
    /// Where the last step went from and to, while the page has not scrolled for the line in another way since.
    @ObservationIgnored private var walkedTo: ClosedRange<CGFloat>?
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private let mouseIsDown: () -> Bool
    /// Lines looked at and rows written, for tests: what one frame costs.
    @ObservationIgnored private(set) var visits = 0
    @ObservationIgnored private(set) var writes = 0

    /// Between two scrolls, so one that still runs is not started again on every frame.
    static let targetInterval = 0.5
    /// A line that stays out of view after this many scrolls is left alone until the next line.
    static let targetTries = 3
    /// Steps toward one line after SwiftUI's jump, each a little less than the page; they use up none of its tries.
    static let walkLimit = 40
    /// Before the page comes back to a long line after a short reply, and before it leaves that line again while it is
    /// still spoken.
    static let returnInterval = 3.0

    public convenience init() {
        self.init(now: { ProcessInfo.processInfo.systemUptime })
    }

    init(
        now: @escaping () -> TimeInterval,
        mouseIsDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }
    ) {
        self.now = now
        self.mouseIsDown = mouseIsDown
        // A gesture or a scroller drag announces itself before it moves; a wheel mouse only as it does. A row has no
        // scroll view yet when it registers, so this hears every scroll view and looks for the rows' own.
        scrollObservers = [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { [weak self] notification in
                let scrolled = (notification.object as? NSScrollView).map(ObjectIdentifier.init)
                MainActor.assumeIsolated { self?.liveScroll(scrolled) }
            }
        }
    }

    isolated deinit {
        layout?.cancel()
        (scrollObservers + pageObservers).forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: From the player

    /// The lines the page shows that the audio reaches.
    public func setLines(_ lines: [Line]) {
        let sorted = lines.enumerated().sorted {
            ($0.element.startMilliseconds, $0.offset) < ($1.element.startMilliseconds, $1.offset)
        }.map(\.element)
        guard sorted != self.lines else { return }
        self.lines = sorted
        indexes = Dictionary(zip(sorted.map(\.id), sorted.indices), uniquingKeysWith: { first, _ in first })
        place()
        for (id, views) in rows { for row in views { row.view?.timed = line(id) != nil } }
        showEveryRow()
    }

    public func line(_ id: String) -> Line? { indexes[id].map { lines[$0] } }

    /// When the line after or before a moment starts, in seconds.
    public func lineStart(from seconds: Double, forward: Bool) -> Double? {
        let time = Self.milliseconds(seconds)
        // Lines that started before the moment, and then also the ones that start at it.
        var index = startedLines(at: time - 1)
        if forward {
            while index < lines.count, lines[index].startMilliseconds <= time { index += 1 }
        } else {
            index -= 1
        }
        return lines.indices.contains(index) ? Double(lines[index].startMilliseconds) / 1_000 : nil
    }

    public func update(isAvailable: Bool, isEngaged: Bool, isPlaying: Bool, rate: Double, seeks: Int) {
        self.rate = rate
        if self.isAvailable != isAvailable { self.isAvailable = isAvailable }
        if !isFollowing, !isPlaying || seeks != self.seeks { isFollowing = true }
        if seeks != self.seeks {
            self.seeks = seeks
            isStale = true
            // The person chose the place, so the page need not stay with the line it followed.
            tries = ("", 0)
        }
        if self.isPlaying != isPlaying {
            self.isPlaying = isPlaying
            // What a click on a word does depends on it.
            for row in rows.values.joined() { row.view?.isPlaying = isPlaying }
        }
        guard self.isEngaged != isEngaged else { return }
        self.isEngaged = isEngaged
        isStale = true
        if !isEngaged {
            seconds = 0
            showEveryRow()
        }
    }

    /// One frame. It also runs while SwiftUI updates the player row, so it changes the rows' text views at once and
    /// `target` in the next turn.
    public func advance(to seconds: Double) {
        guard isEngaged else { return }
        if isStale || seconds < self.seconds {
            self.seconds = seconds
            isStale = false
            place()
            showEveryRow()
        } else {
            self.seconds = seconds
            let time = Self.milliseconds(seconds)
            while started < lines.count, lines[started].startMilliseconds <= time {
                spoken.append(started)
                started += 1
            }
            spoken.removeAll { index in
                visits += 1
                show(lines[index].id)
                return lines[index].endMilliseconds <= time
            }
        }
        follow()
    }

    // MARK: From the page

    /// Whether Jump to Playing has something to do.
    public var canJump: Bool { isPlaying && !isFollowing && showsTranscript }

    public func jumpToPlaying() {
        isFollowing = true
        lastTargetAt = -.infinity
        tries.count = 0
        walks = 0
        follow()
    }

    /// The person moved the transcript, so the page stays where they put it.
    public func userScrolled() {
        guard isPlaying, isFollowing, showsTranscript else { return }
        isFollowing = false
        stopScroll()
    }

    /// The person pressed a key that scrolls the page. The move it makes is theirs, also while a jump or a layout is
    /// under way; a key that cannot move the page leaves following as it is.
    func keyScrolls() {
        keyMove = true
        Task { [weak self] in self?.keyMove = false }
    }

    /// The page scrolls itself to a citation that may also play: that is not the person, and following waits for it.
    func holdTarget() {
        heldAt = now()
        lastTargetAt = heldAt
        // A busy Mac can take longer than that to get there.
        isJumping = true
    }

    /// Scrolls to a line that has a view. False when it has none: the page then jumps there, which builds it.
    func scroll(to target: Target) -> Bool {
        guard let line = frame(of: target.lineID, spokenPart: target.isReturn), let scroll = scrollView else {
            // SwiftUI puts a line it has not built where it guesses the rows above add up to, and asked again it does
            // not move. After its jump the page walks toward the line until the line is built.
            if target.isWalk, let scroll = scrollView, let origin = walk(toward: target.lineID, in: scroll) {
                // At once, as SwiftUI's jump goes.
                let clip = scroll.contentView
                stopScroll()
                walkedTo = min(clip.bounds.minY, origin.y)...max(clip.bounds.minY, origin.y)
                clip.scroll(to: origin)
                scroll.reflectScrolledClipView(clip)
                // The rows it builds can move the page as SwiftUI places them, also once the line is in view.
                holdForLayout()
                return true
            }
            walkedTo = nil
            isJumping = true
            return false
        }
        walkedTo = nil
        let shown = visible(in: scroll)
        let share = target.isTall ? 0 : 0.33
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y +=
            line.minY + share * line.height - shown.lowerBound
            - share * (shown.upperBound - shown.lowerBound)
        // On a whole point, as SwiftUI lays the page out: from a fraction it moves the page by a point after the
        // scroll, and that move would count as the person's.
        bounds.origin.y.round()
        move(scroll, to: clip.constrainBoundsRect(bounds).origin)
        return true
    }

    private func move(_ scroll: NSScrollView, to origin: NSPoint) {
        let clip = scroll.contentView
        goal = origin.y
        if PlayerMotion.reduceMotion {
            clip.scroll(to: origin)
            goal = nil
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = HaloTokens.Motion.snap
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    if self?.goal == origin.y { self?.goal = nil }
                }
            }
        }
        scroll.reflectScrolledClipView(clip)
    }

    /// Where a step toward a line without a view takes the page, from the lines whose rows it shows: up or down by a
    /// little less than the page. Nil when no row is shown, the line lies between them, or the page is at its end.
    private func walk(toward id: String, in scroll: NSScrollView) -> NSPoint? {
        guard let target = indexes[id] else { return nil }
        let shown = rows.compactMap { line, views -> Int? in
            let isShown = views.contains {
                guard let view = $0.view else { return false }
                return !view.isHiddenOrHasHiddenAncestor && view.enclosingScrollView === scroll
            }
            return isShown ? indexes[line] : nil
        }
        guard let first = shown.min(), let last = shown.max() else { return nil }
        guard target < first || target > last else { return nil }
        let page = visible(in: scroll)
        let step = 0.8 * (page.upperBound - page.lowerBound)
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = (bounds.origin.y + (target < first ? -step : step)).rounded()
        let origin = clip.constrainBoundsRect(bounds).origin
        return origin.y == clip.bounds.minY ? nil : origin
    }

    /// Leaves the page where a scroll that still runs has brought it.
    private func stopScroll() {
        guard goal != nil, let clip = scrollView?.contentView else { return }
        goal = nil
        let origin = NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y.rounded())
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            clip.animator().setBoundsOrigin(origin)
        }
    }

    func register(_ view: ReadingTextView, lineID: String) {
        if let index = rows[lineID]?.firstIndex(where: { $0.view === view }) {
            // New words took the old highlight with them.
            if view.appliedBound == -1 { rows[lineID]?[index].shown = nil }
        } else {
            unregister(view)
            rows[lineID, default: []].append(Row(view: view))
        }
        view.leftWithFocus = { [weak self, weak view] in
            let page = view?.enclosingScrollView
            // It comes while SwiftUI draws. AppKit passes the focus on to the title, which would take the next Space.
            Task {
                // Nil when the whole page went.
                guard let page, let window = page.window, !page.isHiddenOrHasHiddenAncestor else { return }
                window.makeFirstResponder(nil)
                self?.focusRequests += 1
            }
        }
        view.isPlaying = isPlaying
        view.timed = line(lineID) != nil
        view.wordAction = { [weak self] location, plays in self?.play(lineID, location, plays) }
        show(lineID, fades: false)
    }

    func unregister(_ view: ReadingTextView) {
        rows = rows.compactMapValues { row in
            let left = row.filter { $0.view != nil && $0.view !== view }
            return left.isEmpty ? nil : left
        }
    }

    // MARK: Rows

    private static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1_000).rounded()) }

    /// Finds the lines that started and the ones being spoken from nothing.
    private func place() {
        let time = Self.milliseconds(seconds)
        started = startedLines(at: time)
        spoken = lines.indices.prefix(started).filter { lines[$0].endMilliseconds > time }
    }

    private func startedLines(at time: Int) -> Int {
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].startMilliseconds <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func showEveryRow() {
        for id in rows.keys { show(id) }
    }

    /// A line that ended is spoken, one that has not started is not, and the one between shows its words.
    private func value(for id: String) -> ReadingHighlight? {
        guard isEngaged else { return nil }
        let spoken = ReadingHighlight(playedUpperBound: .max, current: nil)
        let time = Self.milliseconds(seconds)
        guard let line = line(id), line.startMilliseconds <= time else {
            return ReadingHighlight(playedUpperBound: 0, current: nil)
        }
        return line.endMilliseconds <= time ? spoken : highlight(id, seconds) ?? spoken
    }

    private func show(_ id: String, fades: Bool = true) {
        guard let views = rows[id] else { return }
        let value = value(for: id)
        for (index, row) in views.enumerated() where row.shown != value {
            rows[id]?[index].shown = value
            writes += 1
            row.view?.apply(value, rate: rate, fades: fades)
        }
    }

    // MARK: Following

    private enum Place {
        case inView
        case away(isTall: Bool)
    }

    private func follow() {
        guard isFollowing, isPlaying, showsTranscript, !lines.isEmpty else { return }
        // The page holds still under a press: the person may be selecting words.
        if mouseIsDown() { return stopScroll() }
        // The line that started last, or the first one while nothing was said yet. When that has ended and the other
        // side still speaks a longer line, that one again.
        let index = spoken.last ?? max(started - 1, 0)
        let isReturn = index < started - 1
        let id = lines[index].id
        guard case .away(let isTall) = place(of: id, isReturn: isReturn) else {
            tries.count = 0
            walks = 0
            walkedTo = nil
            isJumping = false
            return
        }
        let time = now()
        let leavesLongLine = target?.isReturn == true && spoken.contains { lines[$0].id == tries.lineID }
        let isSwitch = !tries.lineID.isEmpty && tries.lineID != id && (isReturn || leavesLongLine)
        guard time - lastTargetAt >= (isSwitch ? Self.returnInterval : Self.targetInterval) else { return }
        if tries.lineID != id {
            tries = (id, 0)
            walks = 0
        }
        var walks = isJumping && tries.count > 0 && self.walks < Self.walkLimit && frame(of: id) == nil
        if walks, scrollView.flatMap({ walk(toward: id, in: $0) }) == nil {
            walks = false
            // A walk ends at the page's end, and does not start again for this line.
            if self.walks > 0 { self.walks = Self.walkLimit }
        }
        if walks {
            self.walks += 1
        } else {
            guard tries.count < Self.targetTries else {
                isJumping = false
                return
            }
            tries.count += 1
        }
        lastTargetAt = time
        serial += 1
        let next = Target(lineID: id, isTall: isTall, isReturn: isReturn, serial: serial, isWalk: walks)
        Task { [weak self] in
            guard let self, isFollowing, isPlaying, showsTranscript else { return }
            target = next
        }
    }

    private func place(of id: String, isReturn: Bool) -> Place {
        guard let line = frame(of: id, spokenPart: isReturn), let scroll = scrollView else {
            return .away(isTall: false)
        }
        let shown = visible(in: scroll)
        if isReturn, line.maxY > shown.lowerBound, line.minY < shown.upperBound { return .inView }
        let isTall = line.height > shown.upperBound - shown.lowerBound
        let isShown =
            line.minY >= shown.lowerBound - 1
            && (isTall ? line.minY < shown.upperBound : line.maxY <= shown.upperBound + 1)
        return isShown ? .inView : .away(isTall: isTall)
    }

    /// A line in its scroll view, or only the row of text with its last spoken word; a line without word times is
    /// spoken as a whole. Nil when it has no view. SwiftUI keeps the views of some lines that left, hidden.
    private func frame(of id: String, spokenPart: Bool = false) -> NSRect? {
        guard
            let view = rows[id]?.lazy.compactMap(\.view).first(where: {
                !$0.isHiddenOrHasHiddenAncestor && $0.enclosingScrollView != nil
            }), let scroll = view.enclosingScrollView
        else { return nil }
        watch(scroll)
        var part = view.bounds
        if spokenPart, view.appliedBound < (view.string as NSString).length {
            part = view.rect(ofTextRange: NSRange(location: max(view.appliedBound - 1, 0), length: 1)) ?? part
        }
        return view.convert(part, to: scroll)
    }

    /// From top to bottom in the scroll view, which is flipped; its content runs under the toolbar and the player.
    private func visible(in scroll: NSScrollView) -> Range<CGFloat> {
        let clip = scroll.contentView.frame
        let top = clip.minY + scroll.contentInsets.top
        return top..<max(top, clip.maxY - scroll.contentInsets.bottom)
    }

    // MARK: Who moves the page

    private func liveScroll(_ scrolled: ObjectIdentifier?) {
        guard isPlaying, isFollowing, let scrolled else { return }
        if let found = rows.values.lazy.joined().compactMap({ $0.view?.enclosingScrollView }).first { watch(found) }
        if scrollView.map(ObjectIdentifier.init) == scrolled { userScrolled() }
    }

    /// A live scroll is only one way to move the page: VoiceOver, the keyboard and a selection dragged past the edge
    /// announce nothing, so the reader looks at every move.
    private func watch(_ scroll: NSScrollView) {
        guard scroll !== scrollView else { return }
        pageObservers.forEach(NotificationCenter.default.removeObserver)
        scrollView = scroll
        pageY = scroll.contentView.bounds.minY
        pageSize = size(of: scroll)
        func observe(_ name: Notification.Name, _ view: NSView?, _ run: @escaping @MainActor @Sendable () -> Void) {
            guard let view else { return }
            pageObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { _ in
                    MainActor.assumeIsolated(run)
                })
        }
        pageObservers = []
        observe(NSView.boundsDidChangeNotification, scroll.contentView) { [weak self] in self?.pageMoved() }
        observe(NSView.frameDidChangeNotification, scroll.contentView) { [weak self] in self?.pageResized() }
        observe(NSView.frameDidChangeNotification, scroll.documentView) { [weak self] in self?.pageResized() }
    }

    /// The content's height is in it: SwiftUI moves the page to keep its lines in place when a line above gets more
    /// words or fewer, and as lines are built and measured. A move that comes with it is a layout. The person's wheel,
    /// scroller and keys are heard on their own, so a layout never hides them.
    private func size(of scroll: NSScrollView) -> [CGFloat] {
        let content = scroll.documentView?.frame.size ?? .zero
        return [scroll.contentView.frame.width, scroll.contentView.frame.height, content.width, content.height]
    }

    /// Another size wraps the lines again, and the page moves with them over the next layouts.
    private func pageResized() {
        guard let scroll = scrollView else { return }
        let size = size(of: scroll)
        guard size != pageSize else { return }
        pageSize = size
        holdForLayout()
    }

    /// Takes no move as the person's until a layout pass in which the page held still, after 100 ms.
    private func holdForLayout() {
        layout?.cancel()
        layout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            // At most 20 passes: something that moves the page on every pass, such as the reader's own scroll, still
            // ends it.
            for _ in 0..<Self.layoutPasses {
                guard !Task.isCancelled, let reader = self else { return }
                reader.movedInPass = false
                await Self.layoutPass()
                if !reader.movedInPass { break }
            }
            if !Task.isCancelled { self?.layout = nil }
        }
    }

    static let layoutPasses = 20

    /// For tests: a size change or a step's grace still runs.
    var isHoldingForLayout: Bool { layout != nil }

    /// For tests: who holds the page and where it stands, so a failure says why following did not start or stop.
    var followState: String {
        let clip = scrollView?.contentView
        return "following=\(isFollowing) playing=\(isPlaying) transcript=\(showsTranscript) "
            + "jumping=\(isJumping) tries=\(tries) walks=\(walks) "
            + "walkedTo=\(walkedTo.map { "\($0)" } ?? "none") goal=\(goal.map { "\($0)" } ?? "none") "
            + "layout=\(layout != nil) y=\(clip?.bounds.minY ?? -1) clip=\(clip?.frame ?? .zero) "
            + "content=\(scrollView?.documentView?.frame.height ?? -1) "
            + "page=\(scrollView.map { "\(visible(in: $0))" } ?? "none") rows=\(rows.count)"
    }

    /// Returns after the main run loop's next layout and display, which run as it is about to wait.
    private static func layoutPass() async {
        await withCheckedContinuation { continuation in
            // After every other observer of that moment, the layout and Core Animation's commit among them.
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
            ) { _, _ in continuation.resume() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    /// A move that neither the reader nor a layout made is the person's.
    private func pageMoved() {
        guard let scroll = scrollView else { return }
        let y = scroll.contentView.bounds.minY
        let last = pageY
        guard abs(y - last) >= 1 else { return }
        pageY = y
        movedInPass = true
        pageResized()
        if keyMove {
            keyMove = false
            return userScrolled()
        }
        guard layout == nil, now() - heldAt >= Self.targetInterval else { return }
        // A jump ends when its line is in view, however late a busy Mac makes it. After a step toward the line and
        // its grace, though, a move away from where the step went is the person's (VoiceOver, a dragged selection).
        if isJumping {
            guard let walkedTo, !(walkedTo.lowerBound - 1...walkedTo.upperBound + 1).contains(y) else { return }
            return userScrolled()
        }
        if let goal, (min(last, goal) - 1...max(last, goal) + 1).contains(y) { return }
        // Content that got shorter takes the page up to its new end.
        let end = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        if y < last, y >= end - 1 { return }
        userScrolled()
    }
}
