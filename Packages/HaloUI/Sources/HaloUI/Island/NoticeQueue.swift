import Foundation

/// Orders Halo's notices (improve-notch-island D16, report 17 §5.3). Pure: the clock, the conditions and the
/// user's idle time are injected, and the App draws `visible` on the surface it was posted for.
///
/// One notice is visible at a time. The dictation key beats everything; only P0 and P1 expand on their own,
/// and P2 and P3 show compact at rest until a hover dwell, a click or the shortcut (`expand`) opens them.
public struct NoticeQueue: Sendable {
    /// "Keep notices on screen" (WCAG 2.2.1).
    public enum KeepOnScreen: Sendable, Equatable {
        case standard
        /// Doubles every life.
        case longer
        /// No timer for P0 and P1, nor for a P2 or P3 the user expanded.
        case untilClosed
    }

    public enum Surface: Sendable, Equatable {
        case notch, floatingBar
    }

    public enum Form: Sendable, Equatable {
        /// The 40 pt notice wings.
        case compact
        case expanded
    }

    /// What the App knows about the world, set whenever any of it changes.
    public struct Conditions: Sendable, Equatable {
        /// Warming, listening, paused or writing.
        public var dictationActive = false
        /// Screen locked or asleep.
        public var locked = false
        /// Hide While Presenting is on.
        public var presenting = false
        /// Hidden for 1 hour or until relaunch.
        public var hidden = false
        /// A full-screen app is in front.
        public var fullScreen = false
        /// No confirmed window mode yet. Wait rather than drawing an unsolicited notice over a full-screen app.
        public var fullScreenUnconfirmed = false
        public var dialOpen = false
        /// Keys whose fact a visible Halo window already shows (Settings › Models, Dictations, onboarding).
        public var shownByHaloWindow: Set<String> = []
        /// "Show when Halo needs attention" (P2).
        public var attentionNotices = true
        /// "Show background notices" (P3).
        public var backgroundNotices = true
        public var keepOnScreen: KeepOnScreen = .standard
        /// The surface a notice posted now is drawn on for its whole life.
        public var surface: Surface = .notch
        /// The built-in screen can disappear independently of the chosen surface.
        public var notchAvailable = true

        public init() {}
    }

    public struct Shown: Sendable, Equatable {
        public fileprivate(set) var presentationID = UUID()
        public var notice: HaloNotice
        public var form: Form
        public var surface: Surface
        public var shownAt: TimeInterval
        /// When the notice closes; nil while hover pauses it or when it has no timer.
        public var deadline: TimeInterval?
        /// The time left while hover pauses the countdown.
        public var pausedRemaining: TimeInterval?
        /// The user hovered, expanded or closed it.
        public var interacted: Bool
        fileprivate var returnShow: Bool
        fileprivate var openedFromStatusFigure: Bool
    }

    private struct Entry: Sendable {
        var notice: HaloNotice
        var surface: Surface
        var returnShow: Bool
        /// Retraction does not make a previously announced notice new.
        var announced = false
    }

    private struct Held: Sendable {
        var notice: HaloNotice
        var until: TimeInterval
    }

    private enum Disposition {
        case draw, wait, route, drop
    }

    /// Queued P2 and P3 wait this long after rest or after a P0 or P1 closes.
    public static let quietAfterRest: TimeInterval = 1.5
    public static let p3Interval: TimeInterval = 60
    /// How long the status item's notice line and an unseen P1 last.
    public static let menuLineLife: TimeInterval = 120

    public private(set) var visible: Shown?
    public private(set) var conditions: Conditions
    /// T1 has been shown; the App persists it as `dictation.notch.tipShown`.
    public private(set) var tipShown: Bool

    private var pending: [Entry] = []
    private var menu: Held?
    private var unseen: Held?
    /// Unresolved P2 notices, oldest first.
    private var unresolved: [HaloNotice] = []
    /// P2 shows counted since launch or wake, by key.
    private var countedP2: [String: HaloNotice] = [:]
    /// P2 notices shown while the user was idle, waiting for the first input after `since`.
    private var awaitingReturn: [(notice: HaloNotice, since: TimeInterval)] = []
    private var lastP3At: TimeInterval?
    private var quietSince: TimeInterval
    private var outbox: [HaloNotice.Announcement] = []
    private let holds: @Sendable (HaloNotice) -> Bool

    /// `holds` re-checks a queued notice's condition right before it shows (staleness).
    public init(
        conditions: Conditions = Conditions(), tipShown: Bool = false, now: TimeInterval = 0,
        holds: @escaping @Sendable (HaloNotice) -> Bool = { _ in true }
    ) {
        self.conditions = conditions
        self.tipShown = tipShown
        self.holds = holds
        quietSince = now
    }

    // MARK: Inputs

    public mutating func post(_ notice: HaloNotice, at time: TimeInterval, surface: Surface? = nil) {
        if notice.row == .c1 {
            // The hide confirmation is an immediate last frame, never a queued notice.
            guard visible == nil, holds(notice), gate(notice) == .draw else { return }
            show(Entry(notice: notice, surface: surface ?? conditions.surface, returnShow: false), form: nil, at: time)
            return
        }
        if notice.row == .t1 && tipShown { return }
        if conditions.shownByHaloWindow.contains(notice.key) { return }
        unresolved.removeAll { $0.key == notice.key }
        awaitingReturn.removeAll { $0.notice.key == notice.key }
        if notice.tier == .p2 {
            unresolved.append(notice)
            if countedP2[notice.key] == notice { return }
        }
        let entry = Entry(notice: notice, surface: surface ?? conditions.surface, returnShow: false)
        if var shown = visible, shown.notice.key == notice.key {
            if gate(notice, fromStatusFigure: shown.openedFromStatusFigure) == .draw {
                let replacesPersonalAction = notice.personalID != nil && shown.notice.personalID != notice.personalID
                shown.presentationID = UUID()
                shown.notice = notice
                if notice.tier <= .p1 { shown.form = .expanded }
                if notice.neverExpands { shown.form = .compact }
                let renewed = deadline(for: notice, form: shown.form, from: time)
                // Copy updates preserve a paused countdown. A new personal action gets its full lifetime.
                if renewed == nil || replacesPersonalAction { shown.pausedRemaining = nil }
                if replacesPersonalAction { shown.interacted = false }
                shown.deadline = shown.pausedRemaining == nil ? renewed : nil
                visible = shown
                outbox.append(notice.announce)
                return
            }
            visible = nil
        }
        if let index = pending.firstIndex(where: { $0.notice.key == notice.key }) {
            if !pending[index].announced || pending[index].notice != notice { pending[index] = entry }
        } else {
            pending.append(entry)
        }
        promote(at: time)
    }

    /// The dictation key went down: a visible notice retracts in the same frame.
    public mutating func hotkeyDown(at time: TimeInterval) {
        conditions.dictationActive = true
        if let shown = visible {
            visible = nil
            retract(shown, at: time)
        }
        for entry in pending where entry.notice.tier == .p1 && entry.notice.row != .operationResult {
            route(entry.notice, at: time, announce: false)
        }
        pending.removeAll { $0.notice.tier <= .p1 && $0.notice.row != .operationResult }
    }

    public mutating func update(_ new: Conditions, at time: TimeInterval) {
        let old = conditions
        conditions = new
        if old.dictationActive && !new.dictationActive { quietSince = max(quietSince, time) }
        if !old.locked && new.locked {
            if let shown = visible {
                visible = nil
                retract(shown, at: time)
            }
            pending.removeAll {
                $0.notice.tier == .p0
                    || ($0.notice.tier == .p1 && $0.notice.row != .d8 && $0.notice.row != .operationResult)
            }
        }
        if old.locked && !new.locked { repostAwaiting() }
        if let shown = visible {
            switch gate(shown.notice, fromStatusFigure: shown.openedFromStatusFigure) {
            case .draw:
                if shown.surface == .notch && !new.notchAvailable {
                    visible?.surface = .floatingBar
                    setHovering(false, at: time)
                }
            case .wait:
                visible = nil
                retract(shown, at: time)
            case .route:
                visible = nil
                route(shown.notice, at: time, announce: false)
            case .drop:
                visible = nil
            }
        }
        promote(at: time)
    }

    /// The renderer's timer. `idleSeconds` is the time since the user's last input, polled only while
    /// `needsIdlePolling` is true.
    public mutating func tick(at time: TimeInterval, idleSeconds: TimeInterval = 0) {
        if let menu, time >= menu.until { self.menu = nil }
        if let unseen, time >= unseen.until { self.unseen = nil }
        if !awaitingReturn.isEmpty && !conditions.locked {
            let returned = awaitingReturn.filter { idleSeconds < time - $0.since }
            if !returned.isEmpty {
                awaitingReturn.removeAll { item in returned.contains { $0.notice.key == item.notice.key } }
                for item in returned { enqueueReturn(item.notice) }
            }
        }
        if let shown = visible, let deadline = shown.deadline, time >= deadline {
            visible = nil
            finish(shown, at: time, idleSeconds: idleSeconds)
        }
        promote(at: time)
    }

    /// An armed pointer over the notice pauses its countdown; leaving resumes it with at least 1 s.
    public mutating func setHovering(_ hovering: Bool, at time: TimeInterval) {
        guard var shown = visible else { return }
        if hovering {
            shown.interacted = true
            if let deadline = shown.deadline {
                shown.pausedRemaining = max(deadline - time, 0)
                shown.deadline = nil
            }
        } else if let remaining = shown.pausedRemaining {
            shown.deadline = time + HoverGate.resumedNoticeRemaining(remaining)
            shown.pausedRemaining = nil
        }
        visible = shown
    }

    /// A hover dwell, a click or the shortcut: a compact notice expands (C2 never does). With nothing showing,
    /// the newest unresolved P2 opens expanded.
    public mutating func expand(at time: TimeInterval) {
        if var shown = visible {
            guard shown.form == .compact, !shown.notice.neverExpands else { return }
            shown.form = .expanded
            shown.interacted = true
            if conditions.keepOnScreen == .untilClosed {
                shown.deadline = nil
                shown.pausedRemaining = nil
            }
            visible = shown
            return
        }
        guard let notice = unresolved.last, gate(notice) == .draw else { return }
        pending.removeAll { $0.notice.key == notice.key }
        show(Entry(notice: notice, surface: conditions.surface, returnShow: false), form: .expanded, at: time)
        visible?.interacted = true
    }

    /// A click on the open dial's status figure (D12): its notice shows expanded in place, the unresolved P2 or
    /// else the unseen P1, which then counts as seen. The dial and the automatic notice switches do not block
    /// this explicit request; environmental suppression still applies.
    public mutating func showStatusFigure(at time: TimeInterval) {
        guard visible == nil, let notice = statusFigure(at: time), holds(notice),
            gate(notice, fromStatusFigure: true) == .draw
        else { return }
        if unseen?.notice.key == notice.key { unseen = nil }
        pending.removeAll { $0.notice.key == notice.key }
        show(
            Entry(notice: notice, surface: conditions.surface, returnShow: false), form: .expanded, at: time,
            fromStatusFigure: true)
        visible?.interacted = true
    }

    /// The user closed the notice or took its action.
    public mutating func close(at time: TimeInterval) {
        guard var shown = visible else { return }
        shown.interacted = true
        visible = nil
        finish(shown, at: time, idleSeconds: 0)
        promote(at: time)
    }

    /// The notice's condition no longer holds (a permission came back, a download succeeded).
    public mutating func resolve(key: String, at time: TimeInterval) {
        retire(keys: [key])
        promote(at: time)
    }

    /// Apply one observation's removals and suppression together before promoting any remaining notice.
    public mutating func resolve(keys: Set<String>, conditions: Conditions, at time: TimeInterval) {
        retire(keys: keys)
        update(conditions, at: time)
    }

    private mutating func retire(keys: Set<String>) {
        unresolved.removeAll { keys.contains($0.key) }
        pending.removeAll { keys.contains($0.notice.key) }
        awaitingReturn.removeAll { keys.contains($0.notice.key) }
        for key in keys { countedP2[key] = nil }
        if let menu, keys.contains(menu.notice.key) { self.menu = nil }
        if let visible, keys.contains(visible.notice.key) { self.visible = nil }
    }

    /// A newer dictation supersedes actions from older sessions, including the status figure and menu line.
    public mutating func retireDictationActions(except session: UUID, at time: TimeInterval) {
        retireDictationActions(at: time) { notice, source in
            notice.row != .l1 && notice.row != .operationResult && source != session
        }
    }

    /// Retire the exact deleted sources across every notice home, without touching another dictation's notice.
    public mutating func retireDictationActions(for sessions: Set<UUID>, at time: TimeInterval) {
        retireDictationActions(at: time) { _, source in sessions.contains(source) }
    }

    private mutating func retireDictationActions(at time: TimeInterval, matching: (HaloNotice, UUID) -> Bool) {
        func retired(_ notice: HaloNotice) -> Bool {
            guard let source = notice.sourceSessionID else { return false }
            return matching(notice, source)
        }
        pending.removeAll { retired($0.notice) }
        awaitingReturn.removeAll { retired($0.notice) }
        unresolved.removeAll(where: retired)
        countedP2 = countedP2.filter { !retired($0.value) }
        if let unseen, retired(unseen.notice) { self.unseen = nil }
        if let menu, retired(menu.notice) { self.menu = nil }
        if let visible, retired(visible.notice) { self.visible = nil }
        promote(at: time)
    }

    /// After a wake the same P2 key may show once more.
    public mutating func wake() {
        countedP2 = [:]
    }

    // MARK: Outputs

    /// The status item's notice line, kept 120 s.
    public func menuLine(at time: TimeInterval) -> HaloNotice? {
        guard let menu, time < menu.until else { return nil }
        return menu.notice
    }

    /// The figure right of the housing in an open dial: an unresolved P2, otherwise an unseen P1 within 120 s.
    public func statusFigure(at time: TimeInterval) -> HaloNotice? {
        if let notice = unresolved.last { return notice }
        guard let unseen, time < unseen.until else { return nil }
        return unseen.notice
    }

    /// What Aware shows: the compact form of the newest unresolved P2, or nil for the empty lean.
    public var awareNotice: HaloNotice? {
        guard let notice = unresolved.last, gate(notice) == .draw else { return nil }
        return notice
    }

    /// True while a P2 shows or waits for the user's return, so the App polls the idle time once a second.
    public var needsIdlePolling: Bool { !awaitingReturn.isEmpty || visible?.notice.tier == .p2 }

    /// The next time `tick` can expire or promote a notice. State-blocked entries wait for input,
    /// not a timer. A notice that must wait for the visible one uses that notice's expiry, if any.
    public var nextDeadline: TimeInterval? {
        var times = [menu?.until, unseen?.until].compactMap { $0 }
        if let deadline = visible?.deadline { times.append(deadline) }
        for entry in pending {
            let notice = entry.notice
            guard notice.tier >= .p2, gate(notice) == .draw else { continue }
            if let shown = visible, notice.tier >= shown.notice.tier { continue }
            times.append(eligibleAt(notice))
        }
        return times.min()
    }

    /// The announcements to post, once each, in order. The App posts them through `NoticeCenter`.
    public mutating func takeAnnouncements() -> [HaloNotice.Announcement] {
        defer { outbox = [] }
        return outbox
    }

    /// Private application payloads can be released as soon as the queue drops their token.
    public func containsPersonalNotice(_ id: UUID) -> Bool {
        visible?.notice.personalID == id || pending.contains { $0.notice.personalID == id }
    }

    /// A feature toast's actions can be released as soon as the queue drops its token. One that closed while the user
    /// was away shows again on their return, so it keeps them.
    public func containsFeatureNotice(_ id: UUID) -> Bool {
        visible?.notice.featureID == id || pending.contains { $0.notice.featureID == id }
            || awaitingReturn.contains { $0.notice.featureID == id }
    }

    // MARK: Rules

    /// Whether a notice may be drawn now, ignoring the quiet and rate gates.
    private func gate(_ notice: HaloNotice, fromStatusFigure: Bool = false) -> Disposition {
        let tier = notice.tier
        if conditions.shownByHaloWindow.contains(notice.key) { return .drop }
        if notice.row == .c1 {
            return conditions.hidden && !conditions.locked && !conditions.presenting && !conditions.dictationActive
                ? .draw : .drop
        }
        if notice.row == .t1 && (conditions.presenting || conditions.hidden || conditions.fullScreen) {
            return .drop
        }
        if notice.row == .operationResult && (conditions.locked || conditions.hidden || conditions.presenting) {
            return .wait
        }
        if conditions.locked { return tier >= .p2 || notice.row == .d8 ? .wait : .route }
        if conditions.presenting { return .route }
        if conditions.hidden && tier != .p0 { return .route }
        if !fromStatusFigure {
            if tier == .p2 && !conditions.attentionNotices { return .route }
            if tier == .p3 && !conditions.backgroundNotices { return .route }
        }
        if conditions.dictationActive && !(tier == .p0 && notice.fromHotkey) { return .wait }
        let deferBackground = conditions.fullScreenUnconfirmed || conditions.dialOpen
        if tier >= .p2 && (conditions.fullScreen || (deferBackground && !fromStatusFigure)) { return .wait }
        return .draw
    }

    private func disposition(_ entry: Entry, at time: TimeInterval) -> Disposition {
        let notice = entry.notice
        let base = gate(notice)
        guard base == .draw, notice.tier >= .p2 else { return base }
        return time < eligibleAt(notice) ? .wait : .draw
    }

    /// The first time a P2 or P3 clears all of its time gates.
    private func eligibleAt(_ notice: HaloNotice) -> TimeInterval {
        let quiet = quietSince + Self.quietAfterRest
        guard notice.tier == .p3, !notice.neverExpands, let lastP3At else { return quiet }
        return max(quiet, lastP3At + Self.p3Interval)
    }

    private mutating func promote(at time: TimeInterval) {
        let ordered = pending.enumerated().sorted { a, b in
            a.element.notice.tier == b.element.notice.tier
                ? a.offset < b.offset : a.element.notice.tier < b.element.notice.tier
        }.map(\.element)
        var keep: [Entry] = []
        for entry in ordered {
            if !holds(entry.notice) { continue }
            switch disposition(entry, at: time) {
            case .drop:
                continue
            case .route:
                route(entry.notice, at: time, announce: !entry.announced)
            case .wait:
                keep.append(entry)
            case .draw:
                if let shown = visible {
                    if entry.notice.tier < shown.notice.tier {
                        visible = nil
                        retract(shown, at: time, requeueInto: &keep)
                        show(entry, form: nil, at: time)
                    } else {
                        keep.append(entry)
                    }
                } else {
                    show(entry, form: nil, at: time)
                }
            }
        }
        pending = keep
    }

    private mutating func show(
        _ entry: Entry, form: Form?, at time: TimeInterval, fromStatusFigure: Bool = false
    ) {
        let notice = entry.notice
        let form = form ?? (notice.tier <= .p1 ? .expanded : .compact)
        visible = Shown(
            notice: notice, form: notice.neverExpands ? .compact : form,
            surface: conditions.notchAvailable ? entry.surface : .floatingBar, shownAt: time,
            deadline: deadline(for: notice, form: form, from: time), pausedRemaining: nil, interacted: false,
            returnShow: entry.returnShow, openedFromStatusFigure: fromStatusFigure)
        if notice.row == .t1 { tipShown = true }
        if notice.tier == .p3 && !notice.neverExpands { lastP3At = time }
        if !entry.announced { outbox.append(notice.announce) }
    }

    private func deadline(for notice: HaloNotice, form: Form, from time: TimeInterval) -> TimeInterval? {
        switch conditions.keepOnScreen {
        case .standard:
            return time + notice.life
        case .longer:
            return time + 2 * notice.life
        case .untilClosed:
            if notice.row != .c1 && (notice.tier <= .p1 || form == .expanded) { return nil }
            return time + notice.life
        }
    }

    /// P2 and P3 wait again. A P1 goes to the menu line as unseen unless locked, when only D8 waits.
    private mutating func retract(_ shown: Shown, at time: TimeInterval) {
        var front: [Entry] = []
        retract(shown, at: time, requeueInto: &front)
        pending.insert(contentsOf: front, at: 0)
    }

    private mutating func retract(_ shown: Shown, at time: TimeInterval, requeueInto list: inout [Entry]) {
        switch shown.notice.tier {
        case .p0:
            if shown.notice.home == .menuLine { menu = Held(notice: shown.notice, until: time + Self.menuLineLife) }
        case .p1:
            if shown.notice.row == .operationResult || (shown.notice.row == .d8 && conditions.locked) {
                list.insert(
                    Entry(notice: shown.notice, surface: shown.surface, returnShow: false, announced: true), at: 0)
                return
            }
            if shown.notice.row == .c1 { return }
            if !conditions.locked {
                route(shown.notice, at: time, announce: false)
            }
        case .p2, .p3:
            list.insert(
                Entry(notice: shown.notice, surface: shown.surface, returnShow: shown.returnShow, announced: true),
                at: 0)
        }
    }

    /// Not drawn: the menu line keeps the text and the status figure shows it (an unresolved P2 already does).
    private mutating func route(_ notice: HaloNotice, at time: TimeInterval, announce: Bool) {
        guard notice.row != .personal else { return }
        menu = Held(notice: notice, until: time + Self.menuLineLife)
        if notice.tier == .p1 { unseen = Held(notice: notice, until: time + Self.menuLineLife) }
        if announce && !conditions.locked { outbox.append(notice.announce) }
    }

    /// A notice closed by its timer or by the user.
    private mutating func finish(_ shown: Shown, at time: TimeInterval, idleSeconds: TimeInterval) {
        let notice = shown.notice
        if notice.tier <= .p1 { quietSince = max(quietSince, time) }
        if notice.tier == .p1 && notice.row != .c1 && notice.row != .personal && notice.row != .operationResult
            && !shown.interacted
        {
            unseen = Held(notice: notice, until: time + Self.menuLineLife)
        }
        if notice.home == .menuLine { menu = Held(notice: notice, until: time + Self.menuLineLife) }
        guard notice.tier == .p2 else { return }
        let idleThroughout = !shown.interacted && idleSeconds >= time - shown.shownAt
        if idleThroughout && !shown.returnShow {
            awaitingReturn.append((notice, time))
        } else {
            countedP2[notice.key] = notice
        }
    }

    private mutating func repostAwaiting() {
        let items = awaitingReturn
        awaitingReturn = []
        for item in items { enqueueReturn(item.notice) }
    }

    private mutating func enqueueReturn(_ notice: HaloNotice) {
        guard unresolved.contains(where: { $0.key == notice.key }) else { return }
        pending.removeAll { $0.notice.key == notice.key }
        pending.insert(Entry(notice: notice, surface: conditions.surface, returnShow: true), at: 0)
    }
}
