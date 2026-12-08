import AppKit
import HaloPlatform
import HaloUI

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
    /// Runs inside `commit`, after the frame is recorded (the first-frame stall).
    var afterCommit: (() -> Void)?

    func update(metrics: NotchMetrics) {}

    func commit(_ content: NotchContentState, target: NotchShape, spring: IslandSpring?, at time: TimeInterval) {
        commits.append(Commit(content: content, target: target, spring: spring))
        isShown = true
        afterCommit?()
    }

    func settle() { settles += 1 }

    func orderOut() {
        orderOuts += 1
        isShown = false
    }
}

@MainActor final class FakeNotchBar: NotchBarSink {
    var presentations: [FloatingBarStateMap.Presentation] = []
    var presentation: FloatingBarStateMap.Presentation? { presentations.last }
    func setPresentation(_ presentation: FloatingBarStateMap.Presentation) { presentations.append(presentation) }
}

@MainActor final class FakeNotchStatus: NotchStatusSink {
    var badged = false
    var noticeLine: String?
    func setPresentingBadge(_ on: Bool) { badged = on }
    func setNoticeLine(_ line: String?) { noticeLine = line }
}

/// A fixed pointer the tests move by hand, and monitors that are only counted.
@MainActor final class NotchTestPointer {
    var location = CGPoint.zero
    var buttons = 0
    private(set) var installs = 0
    private(set) var removals = 0
    private(set) var installed = 0

    var provider: @MainActor () -> NotchPointer {
        { [self] in NotchPointer(location: self.location, buttons: self.buttons) }
    }

    var monitors: NotchHitTester.Monitors {
        NotchHitTester.Monitors(
            install: { [self] _ in
                self.installs += 1
                self.installed += 1
                return ["global", "local"]
            },
            remove: { [self] _ in
                self.removals += 1
                self.installed -= 1
            })
    }
}

/// One renderer over fakes at `NotchMetrics.thisMac`, with the island as the surface.
@MainActor struct NotchRig {
    let canvas = FakeNotchCanvas()
    let bar = FakeNotchBar()
    let status = FakeNotchStatus()
    let pointer = NotchTestPointer()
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
        defaults: UserDefaults = NotchRig.scratchDefaults()
    ) {
        let canvas = canvas
        let log = AnnouncementLog()
        announcements = log
        var center = NoticeCenter.Dependencies()
        center.announce = { log.texts.append($0.text) }
        center.idleSeconds = { 0 }
        center.defaults = defaults
        center.tipChord = { tipChord }
        center.effects = effects
        let notices = NoticeCenter(center)
        notices.status = status
        self.notices = notices
        var deps = IslandHost.Dependencies(
            makeCanvas: { _, _ in canvas }, bar: bar, status: status, notices: notices)
        deps.pointer = pointer.provider
        deps.monitors = pointer.monitors
        deps.flush = flush
        deps.popUpMenuOnScreen = { false }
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
