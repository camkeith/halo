import AppKit
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The renderer's seams as recording fakes (improve-notch-island tasks 8.3 to 8.10). Nothing here orders a window in.
@MainActor final class FakeNotchCanvas: NotchCanvas {
    struct Commit {
        var content: NotchContentState
        var target: NotchShape
        var spring: IslandSpring?
    }

    var commits: [Commit] = []
    var orderOuts = 0
    var settles = 0
    var isShown = false
    var sensorActive = false
    var ignoresMouseEvents = true
    var acceptsBodyClicks = false
    var presentedHullPath: CGPath?
    var onHullFrame: (() -> Void)?
    /// The membrane's approach window and the hull's settle state (add-notch-membrane M1, M6).
    var approachActive = false {
        didSet { if oldValue != approachActive { approachChanges += 1 } }
    }
    var hullSettled = true
    var approachChanges = 0
    var actions: NotchContentActions?
    /// Runs inside `commit`, after the frame is recorded (the first-frame stall).
    var afterCommit: (() -> Void)?

    func update(metrics: NotchMetrics) {}
    func observeHullFrames(_ onFrame: @escaping () -> Void) { onHullFrame = onFrame }

    func commit(_ content: NotchContentState, target: NotchShape, spring: IslandSpring?, at time: TimeInterval) {
        commits.append(Commit(content: content, target: target, spring: spring))
        isShown = true
        afterCommit?()
    }

    func settle() { settles += 1 }

    var toastCues: [Bool] = []
    func playToastCue(highContrast: Bool) { toastCues.append(highContrast) }

    func orderOut() {
        orderOuts += 1
        isShown = false
    }
}

@MainActor final class FakeNotchBar: NotchBarSink {
    var presentations: [FloatingBarStateMap.Presentation] = []
    var presentation: FloatingBarStateMap.Presentation? { presentations.last }
    /// The `meetingOnNotch` flag of each call, in step with `presentations` (add-notch-meetings D6).
    var meetingOnNotchFlags: [Bool] = []
    var meetingOnNotch: Bool? { meetingOnNotchFlags.last }
    func setPresentation(_ presentation: FloatingBarStateMap.Presentation, meetingOnNotch: Bool) {
        presentations.append(presentation)
        meetingOnNotchFlags.append(meetingOnNotch)
    }
}

@MainActor final class FakeNotchStatus: NotchStatusSink {
    var badged = false
    var noticeLine: String?
    func setPresentingBadge(_ on: Bool) { badged = on }
    func setNoticeLine(_ notice: HaloNotice?, center: NoticeCenter) { noticeLine = notice.map(NoticeMapping.line) }
}

/// The menu-tracking observer as a recording fake (add-notch-membrane M9): tests post `began()` by hand.
@MainActor final class FakeMenuTracking {
    private(set) var behaviors: [DistributedNotificationCenter.SuspensionBehavior] = []
    private(set) var removals = 0
    private var handler: (@MainActor () -> Void)?

    var installed: Bool { handler != nil }

    var observer: MenuTrackingObserver {
        MenuTrackingObserver(
            add: { [self] behavior, onBegin in
                self.behaviors.append(behavior)
                self.handler = onBegin
                return "token"
            },
            remove: { [self] _ in
                self.handler = nil
                self.removals += 1
            })
    }

    func began() { handler?() }
}

/// A fixed pointer the tests move by hand, and monitors that are only counted.
@MainActor final class NotchTestPointer {
    var location = CGPoint.zero
    var buttons = 0
    private(set) var installs = 0
    private(set) var removals = 0
    private(set) var installed = 0
    private var handler: (@MainActor (NotchHitTester.Event) -> Void)?

    var provider: @MainActor () -> NotchPointer {
        { [self] in NotchPointer(location: self.location, buttons: self.buttons) }
    }

    var monitors: NotchHitTester.Monitors {
        NotchHitTester.Monitors(
            install: { [self] handler in
                self.handler = handler
                self.installs += 1
                self.installed += 1
                return ["global", "local"]
            },
            remove: { [self] _ in
                self.handler = nil
                self.removals += 1
                self.installed -= 1
            })
    }

    func send(_ kind: NotchHitTester.Event.Kind, to point: CGPoint) {
        location = point
        handler?(NotchHitTester.Event(kind: kind, pointer: provider()))
    }
}

/// One renderer over fakes at `NotchMetrics.thisMac`, with the island as the surface.
@MainActor struct NotchRig {
    let canvas = FakeNotchCanvas()
    let bar = FakeNotchBar()
    let status = FakeNotchStatus()
    let pointer = NotchTestPointer()
    let menuTracking = FakeMenuTracking()
    let host: IslandHost
    let notices: NoticeCenter
    let announcements: AnnouncementLog
    let metrics = NotchMetrics.thisMac

    @MainActor final class AnnouncementLog {
        var texts: [String] = []
    }

    /// `effects` are the notice actions' fakes; `defaults` a suite-named domain (never the App's own).
    init(
        flush: @escaping @MainActor () -> Void = {}, gaps: MenuBarGaps? = nil,
        effects: NoticeCenter.Effects = NoticeCenter.Effects(), tipChord: String? = nil,
        liveModelReadiness: (@MainActor (String) -> ModelReadiness?)? = nil,
        defaults: UserDefaults = NotchRig.scratchDefaults(),
        download: @escaping @MainActor () -> NotchDownload = { NotchDownload() },
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        copyClock: any Clock<Duration> = ContinuousClock(),
        dialWakeClock: any Clock<Duration> = ContinuousClock(),
        popUpMenuOnScreen: @escaping @MainActor () -> Bool = { false },
        membranePopUpRead: (@Sendable () async -> Bool)? = nil,
        dialPinned: @escaping @MainActor (Bool) -> Void = { _ in },
        copyRow: @escaping @MainActor (String, @escaping @MainActor () -> Bool) -> Void = { _, _ in },
        perform: @escaping @MainActor (DialAction) -> Bool = { _ in false },
        gettingReady: @escaping @MainActor () -> Bool = { false }
    ) {
        let canvas = canvas
        let log = AnnouncementLog()
        announcements = log
        var center = NoticeCenter.Dependencies()
        center.clock = clock
        center.announce = { log.texts.append($0.text) }
        center.idleSeconds = { 0 }
        center.defaults = defaults
        center.tipChord = { tipChord }
        center.liveModelReadiness = liveModelReadiness
        center.effects = effects
        let notices = NoticeCenter(center)
        notices.status = status
        self.notices = notices
        var deps = IslandHost.Dependencies(
            makeCanvas: { _, actions in
                canvas.actions = actions
                return canvas
            },
            bar: bar, status: status, notices: notices)
        deps.pointer = pointer.provider
        deps.monitors = pointer.monitors
        deps.flush = flush
        deps.clock = clock
        deps.copyClock = copyClock
        deps.dialWakeClock = dialWakeClock
        deps.popUpMenuOnScreen = popUpMenuOnScreen
        deps.membranePopUpRead = membranePopUpRead ?? { await MainActor.run { popUpMenuOnScreen() } }
        deps.menuTracking = menuTracking.observer
        deps.dialPinned = dialPinned
        deps.copyRow = copyRow
        deps.perform = perform
        deps.download = download
        deps.gettingReady = gettingReady
        if let gaps { deps.gapsPeriodic = { gaps.setPeriodic($0) } }
        host = IslandHost(deps)
        var snapshot = IslandHost.Snapshot()
        snapshot.surface = .island
        snapshot.metrics = metrics
        snapshot.reduceMotion = true
        host.update(snapshot)
    }

    /// A fresh suite-named defaults domain.
    static func scratchDefaults() -> UserDefaults {
        let name = "halo.tests.notch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// Applies one change to the renderer's snapshot.
    func update(_ change: (inout IslandHost.Snapshot) -> Void) {
        var snapshot = host.snapshot
        change(&snapshot)
        host.update(snapshot)
    }

    /// A global point from shape-local coordinates (x from the notch axis, y down from the top edge).
    func global(x: CGFloat, y: CGFloat) -> CGPoint {
        CGPoint(x: metrics.cx + x, y: metrics.top - y)
    }

    /// Lets queued main-actor work (the re-tests' tasks, AppKit's run loop) run once.
    static func turn() async {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// `NotchTools` over recording actions, suite-named settings and a renderer over fakes (tasks 10.1 to 10.4).
@MainActor final class NotchToolsRig {
    let rig: NotchRig
    let defaults = NotchRig.scratchDefaults()
    let settings: DictationSettings
    let cleanup: CleanupSettings
    /// The status item's actions, in order.
    var calls: [String] = []
    /// What a fake inserter pasted.
    var inserted: [String] = []
    var last: LastTranscript?
    var historyOn = true
    var hide: CaptureHideState = .shown
    var devices: [InputDevice] = []
    var statusItemHidden = false
    var statusMenu: NSMenu?
    var toggle: @MainActor (String) async -> Bool? = { _ in nil }
    /// Every menu popped up, with its anchor.
    var popUps: [(menu: NSMenu, at: CGPoint)] = []
    private(set) var tools: NotchTools!

    init(rig: NotchRig = NotchRig()) {
        self.rig = rig
        settings = DictationSettings(defaults: defaults, globe: { .doNothing })
        cleanup = CleanupSettings(defaults: defaults)
        let actions = StatusItemController.Actions(
            start: { [unowned self] in self.calls.append("start") },
            stop: { [unowned self] in self.calls.append("stop") },
            togglePause: { [unowned self] in self.calls.append("togglePause") },
            pasteLast: { [unowned self] in
                self.calls.append("pasteLast")
                if let last = self.last { self.inserted.append(last.text) }
            },
            copyLast: { [unowned self] in
                self.calls.append("copyLast")
                return true
            },
            pasteLastAsSpoken: { [unowned self] in
                self.calls.append("pasteLastAsSpoken")
                if let last = self.last { self.inserted.append(last.rawText) }
            },
            copyLastAsSpoken: { [unowned self] in
                self.calls.append("copyLastAsSpoken")
                return true
            },
            insertNow: { [unowned self] in self.calls.append("insertNow") },
            cancelDictation: { [unowned self] in self.calls.append("cancelDictation") },
            recordMeeting: { [unowned self] in self.calls.append("recordMeeting") },
            toggleMeetingPause: { [unowned self] in self.calls.append("toggleMeetingPause") },
            openMeeting: { [unowned self] in self.calls.append("openMeeting") },
            recordOffer: { [unowned self] in self.calls.append("recordOffer") },
            startMeeting: { [unowned self] in self.calls.append("startMeeting") },
            stopMeeting: { [unowned self] in self.calls.append("stopMeeting") },
            pauseMeeting: { [unowned self] in self.calls.append("pauseMeeting") },
            resumeMeeting: { [unowned self] in self.calls.append("resumeMeeting") },
            recordOfferedCall: { [unowned self] pid, app in
                self.calls.append("recordOfferedCall \(pid.map(String.init) ?? "-") \(app)")
            })
        var deps = NotchTools.Dependencies(
            actions: actions, settings: settings, cleanup: cleanup, lastTranscript: { [unowned self] in self.last })
        deps.historyOn = { [unowned self] in self.historyOn }
        deps.capturing = { [unowned self] in IslandHost.capturing(self.rig.host.snapshot.state) }
        deps.hideState = { [unowned self] in self.hide }
        deps.setHideState = { [unowned self] in self.hide = $0 }
        deps.toggleAIEdit = { [unowned self] id in await self.toggle(id) }
        deps.openDictations = { [unowned self] id in self.calls.append("openDictations \(id ?? "-")") }
        deps.openHalo = { [unowned self] in self.calls.append("openHalo") }
        deps.openSettings = { [unowned self] in self.calls.append("openSettings") }
        deps.devices = { [unowned self] in self.devices }
        deps.statusItemHidden = { [unowned self] in self.statusItemHidden }
        deps.statusMenu = { [unowned self] in self.statusMenu }
        deps.languages = SettingsInputs.languages(locale: Locale(identifier: "en_US"))
        deps.popUp = { [unowned self] menu, point in self.popUps.append((menu, point)) }
        deps.pointer = { .zero }
        tools = NotchTools(deps)
        tools.host = self.rig.host
    }

    /// Hands the last transcript and history to the renderer, as the live link does on every change.
    func sync() {
        let last = last
        let historyOn = historyOn
        rig.update {
            $0.lastTranscript = last
            $0.historyOn = historyOn
        }
    }

    /// Opens the dial with a click on the housing, where the pointer then rests, and returns its body.
    func openDial() -> NotchContentState.Dial? {
        let housing = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.pointer.location = housing
        rig.host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
        return dial
    }

    /// The actionable dial, excluding a body retained only for the outgoing fade.
    var dial: NotchContentState.Dial? {
        guard let content = rig.canvas.commits.last?.content, content.contentShown,
            case .dial(let dial) = content.body
        else { return nil }
        return dial
    }

    /// Chooses the row titled `title` in `menu`, or in the submenu `path` leads to.
    func choose(_ title: String, in menu: NSMenu, path: [String] = []) {
        var current = menu
        for step in path {
            guard let next = current.item(withTitle: step)?.submenu else {
                Issue.record("no submenu \(step)")
                return
            }
            current = next
        }
        let index = current.indexOfItem(withTitle: title)
        guard index >= 0 else {
            Issue.record("no row \(title)")
            return
        }
        current.performActionForItem(at: index)
    }
}
