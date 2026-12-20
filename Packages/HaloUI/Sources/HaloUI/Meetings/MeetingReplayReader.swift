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
        /// The same line can be asked for again.
        public var serial: Int
    }

    /// The meeting's audio is ready to play.
    public private(set) var isAvailable = false
    public private(set) var isPlaying = false
    /// Off once the person scrolls while the meeting plays.
    public private(set) var isFollowing = true
    /// The page scrolls when this changes.
    public private(set) var target: Target?

    /// Whether the page shows the transcript and not the summary. The page sets it; nothing scrolls while it is false.
    @ObservationIgnored public var showsTranscript = false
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

    @ObservationIgnored private var rows: [String: Row] = [:]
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
    @ObservationIgnored private weak var scrollView: NSScrollView?
    @ObservationIgnored private var scrollObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var lastTargetAt = -Double.infinity
    @ObservationIgnored private var tries = (lineID: "", count: 0)
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private let now: () -> TimeInterval
    /// Lines looked at and rows written, for tests: what one frame costs.
    @ObservationIgnored private(set) var visits = 0
    @ObservationIgnored private(set) var writes = 0

    /// Between two scrolls, so one that still runs is not started again on every frame.
    static let targetInterval = 0.5
    /// A line that stays out of view after this many scrolls is left alone until the next line.
    static let targetTries = 3

    public convenience init() {
        self.init(now: { ProcessInfo.processInfo.systemUptime })
    }

    init(now: @escaping () -> TimeInterval) {
        self.now = now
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
        scrollObservers.forEach(NotificationCenter.default.removeObserver)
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
        showEveryRow()
    }

    public func line(_ id: String) -> Line? { indexes[id].map { lines[$0] } }

    public func update(isAvailable: Bool, isEngaged: Bool, isPlaying: Bool, rate: Double, seeks: Int) {
        self.rate = rate
        if self.isAvailable != isAvailable { self.isAvailable = isAvailable }
        if !isFollowing, !isPlaying || seeks != self.seeks { isFollowing = true }
        if seeks != self.seeks {
            self.seeks = seeks
            isStale = true
        }
        if self.isPlaying != isPlaying { self.isPlaying = isPlaying }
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
        follow()
    }

    /// The person scrolled the transcript, by hand or by key, so the page stays where they put it.
    public func userScrolled() {
        if isPlaying, isFollowing, showsTranscript { isFollowing = false }
    }

    /// The page scrolls itself to a citation that also plays, so following waits for that.
    func holdTarget() { lastTargetAt = now() }

    func register(_ view: ReadingTextView, lineID: String) {
        if rows[lineID]?.view !== view {
            unregister(view)
            rows[lineID] = Row(view: view)
        } else if view.appliedBound == -1 {
            // New words took the old highlight with them.
            rows[lineID]?.shown = nil
        }
        show(lineID, fades: false)
    }

    func unregister(_ view: ReadingTextView) {
        rows = rows.filter { $0.value.view != nil && $0.value.view !== view }
    }

    // MARK: Rows

    private static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1_000).rounded()) }

    /// Finds the lines that started and the ones being spoken from nothing.
    private func place() {
        let time = Self.milliseconds(seconds)
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].startMilliseconds <= time { low = middle + 1 } else { high = middle }
        }
        started = low
        spoken = lines.indices.prefix(low).filter { lines[$0].endMilliseconds > time }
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
        guard let view = rows[id]?.view else { return }
        let value = value(for: id)
        guard rows[id]?.shown != value else { return }
        rows[id]?.shown = value
        writes += 1
        view.apply(value, rate: rate, fades: fades)
    }

    // MARK: Following

    private enum Place {
        case inView
        case away(isTall: Bool)
    }

    private func follow() {
        guard isFollowing, isPlaying, showsTranscript, !lines.isEmpty else { return }
        let time = now()
        guard time - lastTargetAt >= Self.targetInterval else { return }
        // The line that started last, or the first one while nothing was said yet.
        let id = lines[max(started - 1, 0)].id
        guard case .away(let isTall) = place(of: id) else {
            tries.count = 0
            return
        }
        if tries.lineID != id { tries = (id, 0) }
        guard tries.count < Self.targetTries else { return }
        tries.count += 1
        lastTargetAt = time
        serial += 1
        let next = Target(lineID: id, isTall: isTall, serial: serial)
        Task { [weak self] in
            guard let self, isFollowing, isPlaying, showsTranscript else { return }
            target = next
        }
    }

    private func place(of id: String) -> Place {
        guard let view = rows[id]?.view, let scroll = view.enclosingScrollView else { return .away(isTall: false) }
        scrollView = scroll
        let insets = scroll.contentInsets
        let clip = scroll.contentView.frame
        // In the scroll view, which is flipped; its content runs under the toolbar and under the player.
        let top = clip.minY + insets.top
        let bottom = clip.maxY - insets.bottom
        let line = view.convert(view.bounds, to: scroll)
        let isTall = line.height > bottom - top
        let isShown = line.minY >= top - 1 && (isTall ? line.minY < bottom : line.maxY <= bottom + 1)
        return isShown ? .inView : .away(isTall: isTall)
    }

    private func liveScroll(_ scrolled: ObjectIdentifier?) {
        guard isPlaying, isFollowing, let scrolled else { return }
        if let found = rows.values.lazy.compactMap({ $0.view?.enclosingScrollView }).first { scrollView = found }
        if scrollView.map(ObjectIdentifier.init) == scrolled { userScrolled() }
    }
}
