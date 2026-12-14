import AppKit
import Darwin
import HaloPlatform
import HaloUI
import QuartzCore
import SwiftUI

/// Borderless notch panel. Never key or main (design.md 9.1).
final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { IslandPanelSpec.canBecomeKey }
    override var canBecomeMain: Bool { IslandPanelSpec.canBecomeMain }

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        collectionBehavior = [
            .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        isFloatingPanel = true
        // AppKit resets the window level when it starts floating.
        level = NSWindow.Level(rawValue: IslandPanelSpec.level)
        hidesOnDeactivate = false
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = false
    }
}

/// Body hosting view. Clicks wait for the gate, and a closed gate swallows them (design.md D6).
final class IslandHostView: NSHostingView<IslandBodyView> {
    var acceptsClicks = false

    override func hitTest(_ point: NSPoint) -> NSView? { acceptsClicks ? super.hitTest(point) : self }

    override func mouseDown(with event: NSEvent) {
        guard acceptsClicks else { return }
        super.mouseDown(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Housing hit target. The tracking area is the only pointer source at rest.
@MainActor final class IslandSensorView: NSView {
    var onMouse: ((NSEvent) -> Void)?
    var onClick: (() -> Void)?
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        onEnter?()
        onMouse?(event)
    }

    override func mouseMoved(with event: NSEvent) { onMouse?(event) }
    override func mouseExited(with event: NSEvent) {
        onExit?()
        onMouse?(event)
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// The notch island beside the floating bar. Panels are ordered front only from `start`, which a test host never
/// reaches. Meetings and always-on stay on the floating bar (D17).
@MainActor final class IslandHost {
    private struct Notice {
        enum Effect {
            case dismiss
            case paste
            /// The main window on Dictations, selecting the dictation (add-dictation-history D13).
            case open(String?)
            case openAnswer(AskNotices.Notice)
            /// A learning or Teach Halo notice's Undo or Add (add-personalization D17).
            case personal
        }

        var kind: NoticeKind
        var title: String
        var action: String
        var effect: Effect
    }

    private let dictation: DictationController
    private let settings: DictationSettings
    private let bar: FloatingBarController
    /// Whether a dictation is kept in Dictations now (add-dictation-history D13).
    private let keepsDictations: @MainActor () -> Bool
    private let openDictations: @MainActor (String?) -> Void
    /// Whether the current no-field notice's dictation was saved, read when the notice appears.
    private var noFieldSaved = false
    /// The recovered notice's count and the dictation its Open selects (D4).
    private var recovered: (count: Int, id: String)?
    private weak var askNotices: AskNotices?
    /// The dial's Quick Ask control (add-ask D22): summons the panel; the chord shows only while registered.
    private var quickAsk: QuickAskDial?

    struct QuickAskDial {
        var summon: @MainActor () -> Void
        var chord: @MainActor () -> String?
    }

    /// Ask's working ring (add-ask D22): chats writing or waiting, and since when any were.
    private var askActivity: [String: AskRunner.Activity] = [:]
    private var askBusySince: Date?
    private var ringTask: Task<Void, Never>?
    private var ringPanel: IslandPanel?
    private var ringHost: NSHostingView<AnyView>?
    /// Opens Ask's chat list in the main window; the ring's click.
    var openChats: (() -> Void)?
    /// Whether the ring is drawn now (tests and the parity check read it).
    private(set) var showsAskRing = false
    static let askRingDelay: TimeInterval = 30
    private var shownAskNoticeID: UUID?
    /// The learning or Teach Halo notice on the island, and one asked for during a dictation, shown when the island
    /// is back at rest (add-personalization D17).
    private var personal: PersonalNotice?
    private var pendingPersonal: PersonalNotice?
    private var machine = IslandMachine()
    private var hover = HoverGate()
    private var strike = StrikeDirector()
    private var applyGate = IslandSettingsApply()
    private var clickGate = BodyClickGate()
    private var lowFollower = MeterFollower()
    private var highFollower = MeterFollower()
    private var started = false
    private var locked = false
    private var token: IslandMotionToken = .none
    private var live = IslandSettings.defaults
    private var lastLatency: Double?
    private var microphone = "Microphone"
    private var menuIsOpen = false
    private var bodyVisible = false
    private var noticeHovering = false
    private var bodyWasNotice = false
    private var sensorFrame = NSRect.zero
    private var bodyFrame = NSRect.zero
    private var probeGeneration = 0
    private let axReader = AXReader()
    private let meterLink = IslandMeterLink()
    private var canvas: IslandPanel?
    private var sensor: IslandPanel?
    private var body: IslandPanel?
    private var sensorView: IslandSensorView?
    private var hostView: IslandHostView?
    private var tree: IslandLayerTree?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var holdTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?
    private var silenceCheck: Task<Void, Never>?
    private var lastMeterTick: TimeInterval?
    private var observers: [NSObjectProtocol] = []

    init(
        dictation: DictationController, settings: DictationSettings, bar: FloatingBarController,
        keepsDictations: @escaping @MainActor () -> Bool = { false },
        openDictations: @escaping @MainActor (String?) -> Void = { _ in }
    ) {
        self.dictation = dictation
        self.settings = settings
        self.bar = bar
        self.keepsDictations = keepsDictations
        self.openDictations = openDictations
    }

    /// Shows the recovered notice once, from rest only (D4); the machine ignores it during a dictation.
    func showRecovered(count: Int, newestID: String) {
        recovered = (count, newestID)
        post(machine.handle(.recovered(count: count)))
        guard machine.capture == .fault(.recovered) else { return }
        armNotice()
        refresh()
    }

    /// Shows a learning or Teach Halo notice from rest; during a dictation it waits until the island is at rest again
    /// (add-personalization D12, D17). A confirmation has no Cancel here: letting it close is Cancel.
    func showPersonal(_ notice: PersonalNotice) {
        pendingPersonal = notice
        flushPersonal()
        refresh()
    }

    private func flushPersonal() {
        guard let notice = pendingPersonal, machine.capture == .rest else { return }
        pendingPersonal = nil
        personal = notice
        post(machine.handle(.personal(message: notice.notice.message)))
        guard machine.capture == .fault(.personal) else { return }
        armNotice()
    }

    /// Builds the three panels. Nothing is ordered front until the island is the surface and there is something to draw.
    func start(askNotices: AskNotices? = nil, quickAsk: QuickAskDial? = nil) {
        guard !started else { return }
        started = true
        self.askNotices = askNotices
        self.quickAsk = quickAsk
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 200, height: 40)
        canvas = makePanel(frame)
        sensor = makePanel(frame)
        body = makePanel(frame)
        canvas?.ignoresMouseEvents = IslandPanelSpec.canvasIgnoresMouse
        canvas?.contentView?.wantsLayer = true
        canvas?.contentView?.layer?.isGeometryFlipped = true
        sensor?.ignoresMouseEvents = false
        sensor?.unregisterDraggedTypes()
        sensor?.backgroundColor = HaloTokens.Color.islandHull.nsColor.withAlphaComponent(IslandPanelSpec.sensorAlpha)
        let view = IslandSensorView(frame: frame)
        view.onEnter = { [weak self] in self?.pointerEnteredSensor() }
        view.onExit = { [weak self] in self?.samplePointer(NSEvent.mouseLocation, buttons: NSEvent.pressedMouseButtons)
        }
        view.onMouse = { [weak self] _ in
            self?.samplePointer(NSEvent.mouseLocation, buttons: NSEvent.pressedMouseButtons)
        }
        view.onClick = { [weak self] in self?.sensorClicked() }
        sensorView = view
        sensor?.contentView = view
        let host = IslandHostView(
            rootView: IslandBodyView(content: .dial(DialModel()), onAction: { [weak self] id in self?.perform(id) }))
        host.appearance = NSAppearance(named: .darkAqua)
        hostView = host
        body?.contentView = host
        body?.allowsToolTipsWhenApplicationIsInactive = true
        body?.backgroundColor = .clear
        if let layer = canvas?.contentView?.layer {
            let tree = IslandLayerTree(size: frame.size)
            layer.addSublayer(tree.root)
            self.tree = tree
        }
        meterLink.onWake = { [weak self] in self?.noteGateOpened() }
        let wake = meterLink.wake
        meterLink.connect(MeterSinkReceiver.make(wake: wake))
        meterLink.startWaiter()
        dictation.setGateOpenedHook { [wake] in wake.signal() }
        dictation.beforeCapturePaint = { [weak self] in self?.commitListeningFrame() }
        observeAppearance()
        observe()
    }

    /// Hotkey path: the wing animation is committed and flushed before capture starts (D4).
    private func commitListeningFrame() {
        let show = DictationSurfaces.islandShows(
            surface: currentSurface(), hideState: dictation.hideState, locked: locked, presenter: dictation.presenter)
        dictation.islandOwnsAnnouncements = show
        guard show else { return }
        if machine.capture == .listening || machine.capture == .warming { return }
        holdTask?.cancel()
        let name = dictation.hotkeyFocus?.appName
        let step = machine.handle(
            .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: name))
        post(step)
        microphone = InputDevice.current()?.name ?? "Microphone"
        guard let screen = pointerScreen(), let geometry = NotchGeometry.live(screen: screen), geometry.allowsIsland
        else { return }
        layout(geometry, on: screen, spring: .morph)
        IslandMachine.commitHotkey(flush: { CATransaction.flush() }, capture: {})
        armFocus()
        armElapsed()
        syncMeterLink()
    }

    private func makePanel(_ frame: NSRect) -> IslandPanel {
        let panel = IslandPanel(frame: frame)
        panel.contentView?.wantsLayer = true
        return panel
    }

    private func observe() {
        withObservationTracking {
            _ = dictation.state
            _ = dictation.hideState
            _ = dictation.presenter
            _ = settings.showHaloIn
            _ = settings.showLatency
            _ = settings.showLastDictation
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func observeAppearance() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
            (workspace, NSWorkspace.screensDidSleepNotification), (workspace, NSWorkspace.screensDidWakeNotification),
            (center, NSApplication.didChangeScreenParametersNotification),
            (center, Notification.Name.NSProcessInfoPowerStateDidChange),
        ]
        for (source, name) in names {
            let token = source.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let posted = note.name
                Task { @MainActor in self?.note(posted) }
            }
            observers.append(token)
        }
        let lockedName = Notification.Name("com.apple.screenIsLocked")
        let unlockedName = Notification.Name("com.apple.screenIsUnlocked")
        for name in [lockedName, unlockedName] {
            let token = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) {
                [weak self] note in
                let posted = note.name
                Task { @MainActor in self?.note(posted) }
            }
            observers.append(token)
        }
    }

    private func note(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.screensDidSleepNotification, Notification.Name("com.apple.screenIsLocked"):
            locked = name.rawValue == "com.apple.screenIsLocked" ? true : locked
            if name == NSWorkspace.screensDidSleepNotification || locked { hidePanels() }
        case NSWorkspace.screensDidWakeNotification: refresh()
        case Notification.Name("com.apple.screenIsUnlocked"):
            locked = false
            refresh()
        case Notification.Name.NSProcessInfoPowerStateDidChange: applyFrameCap()
        default:
            machine.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            refresh()
        }
    }

    private func refresh() {
        let ask = askNotices?.notice.flatMap { $0.destination == .island ? $0 : nil }
        let preference = HaloSurfacePreference(rawValue: settings.showHaloIn) ?? .automatic
        let staged = IslandSettings(
            showHaloIn: preference, showLatency: settings.showLatency, showLastDictation: settings.showLastDictation)
        let capturing = Self.capturing(dictation.state)
        applyGate.capturing = capturing
        applyGate.edit(staged)
        if !capturing { applyGate.stateBoundary() }
        live = applyGate.live
        machine.showLatency = live.showLatency
        machine.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let surface = currentSurface()
        let showIsland = DictationSurfaces.islandShows(
            surface: surface, hideState: dictation.hideState, locked: locked, presenter: dictation.presenter)
        dictation.islandOwnsAnnouncements = showIsland
        bar.setYieldsToIsland(showIsland)
        if machine.capture == .fault(.askReady), !showIsland || shownAskNoticeID != ask?.id {
            noticeTask?.cancel()
            post(machine.handle(.noticeEnded))
        }
        guard showIsland else {
            hidePanels()
            return
        }
        drive(dictation.state)
        flushPersonal()
        guard let screen = pointerScreen(), let geometry = NotchGeometry.live(screen: screen), geometry.allowsIsland
        else {
            hidePanels()
            return
        }
        if machine.capture == .rest, dictation.state == .idle, let ask, shownAskNoticeID != ask.id {
            shownAskNoticeID = ask.id
            post(machine.handle(.askReady))
            armNotice()
        }
        hover.setClickOnly(hover.clickOnly || geometry.menuBarAutoHides)
        layout(geometry, on: screen, spring: spring(for: token))
    }

    private func hidePanels() {
        for panel in [canvas, sensor, body] { panel?.orderOut(nil) }
        hideAskRing()
        removeMonitors()
        meterLink.pause()
        bodyVisible = false
    }

    private func drive(_ state: DictationState) {
        if dictation.hideState != .shown {
            if machine.capture != .hidden { post(machine.handle(.hide)) }
            return
        }
        if machine.capture == .hidden { post(machine.handle(.show)) }
        let name = dictation.hotkeyFocus?.appName ?? machine.appName
        switch state {
        case .idle:
            switch machine.capture {
            case .strike, .fault, .rest, .hidden: break
            default:
                holdTask?.cancel()
                post(machine.handle(.cancel))
            }
        case .listening:
            if machine.capture == .paused {
                post(machine.handle(.resume))
            } else if machine.capture != .listening && machine.capture != .warming {
                holdTask?.cancel()
                post(
                    machine.handle(
                        .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: name)))
                microphone = InputDevice.current()?.name ?? microphone
                armFocus()
            }
            armElapsed()
            syncMeterLink()
        case .paused:
            if machine.capture == .listening {
                post(machine.handle(.pause))
            } else if machine.capture != .paused {
                post(
                    machine.handle(
                        .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: name)))
                post(machine.handle(.pause))
            }
            meterLink.pause()
            elapsedTask?.cancel()
            elapsedTask = nil
        case .finalizing:
            if machine.capture == .listening || machine.capture == .paused || machine.capture == .warming {
                post(machine.handle(.release(over150ms: true)))
                meterLink.pause()
            }
        case .inserted(_, let app):
            guard machine.capture != .strike, machine.capture != .rest else { return }
            let latency = latencySeconds()
            if let latency { lastLatency = latency }
            post(machine.handle(.pasteDispatched(latencySeconds: live.showLatency ? latency : nil, appName: app)))
            beginHold()
        case .failed(let failure): driveFailure(failure, app: name)
        }
    }

    private func driveFailure(_ failure: DictationFailure, app: String?) {
        meterLink.pause()
        switch failure {
        case .microphoneUnavailable:
            guard machine.capture != .fault(.microphone) else { return }
            post(machine.handle(.microphoneLost))
        case .noSpeechEngine:
            guard machine.capture != .fault(.model) else { return }
            post(machine.handle(.modelFailed))
        case .transcriptionFailed:
            guard machine.capture != .fault(.transcriptionFailed) else { return }
            post(machine.handle(.transcriptionFailed))
        case .nothingHeard:
            guard machine.capture != .fault(.heardNothing) else { return }
            post(machine.handle(.nothingHeard))
        case .copiedInstead(.noTextField, _):
            guard machine.capture != .fault(.noField) else { return }
            noFieldSaved = keepsDictations()
            post(machine.handle(.noTextField))
        case .copiedInstead(.couldNotType, let appName):
            guard machine.capture != .fault(.couldNotType) else { return }
            post(machine.handle(.pasteFailed(appName: appName ?? app ?? "the app")))
        case .notInserted(.pasteboardRejected, _):
            guard let id = dictation.pasteboardRejectionID, let step = machine.showPasteboardRejection(id: id) else {
                return
            }
            post(step)
        case .copiedInstead(_, let appName), .notInserted(_, let appName):
            guard machine.capture != .fault(.couldNotType) else { return }
            post(machine.handle(.pasteFailed(appName: appName ?? app ?? "the app")))
        }
        armNotice()
    }

    private func post(_ step: IslandStep) {
        token = step.token
        guard let text = step.announcement, dictation.islandOwnsAnnouncements else { return }
        let priority: NSAccessibilityPriorityLevel = step.highPriority ? .high : .medium
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    private func layout(_ geometry: NotchGeometry, on screen: NSScreen, spring: IslandSpring?) {
        let reveal = currentReveal()
        let now = Date().timeIntervalSinceReferenceDate
        if bodyVisible != (reveal == .open || reveal == .notice) {
            if reveal == .open || reveal == .notice {
                clickGate.closeAt = nil
                if clickGate.openStarted == nil { clickGate.openStarted = now }
            } else {
                clickGate.openStarted = nil
                clickGate.closeAt = now
            }
        }
        let noticeNow = currentNotice() != nil
        if bodyVisible, noticeNow != bodyWasNotice { clickGate.swappedAt = now }
        bodyWasNotice = noticeNow
        bodyVisible = reveal == .open || reveal == .notice
        let wingsOut = wingWidth() > 0
        let sensorRect = IslandPanelSpec.sensorRect(geometry: geometry, peeking: reveal == .peek, wingsOut: wingsOut)
        sensorFrame = NSRect(
            x: geometry.housing.minX, y: screen.frame.maxY - sensorRect.height, width: sensorRect.width,
            height: sensorRect.height)
        sensor?.setFrame(sensorFrame, display: false)
        sensorView?.frame = NSRect(origin: .zero, size: sensorFrame.size)
        let bodySize = bodySize(for: reveal)
        bodyFrame = NSRect(
            x: geometry.housing.midX - bodySize.width / 2, y: screen.frame.maxY - geometry.m - bodySize.height,
            width: bodySize.width, height: bodySize.height)
        if bodyVisible { body?.setFrame(bodyFrame, display: false) }
        let canvasFrame = canvasRect(screen: screen)
        canvas?.setFrame(canvasFrame, display: false)
        if let root = tree?.root { root.position = CGPoint(x: geometry.housing.midX - canvasFrame.minX, y: 0) }
        let shape = IslandLayerTree.LiveShape(
            wing: wingWidth(), peek: reveal == .peek ? geometry.peekDrop : 0,
            bodyWidth: bodyVisible ? bodySize.width : 0, bodyHeight: bodyVisible ? bodySize.height : 0)
        let picture = picture(for: reveal)
        tree?.showLive(
            picture, geometry: geometry, shape: shape, spring: machine.reduceMotion ? nil : spring,
            reduceMotion: machine.reduceMotion)
        caption()
        let clicks = clickGate.accepts(at: now, reveal: reveal == .notice ? .notice : (bodyVisible ? .open : .closed))
        hostView?.acceptsClicks = clicks
        body?.ignoresMouseEvents = !bodyVisible
        hostView?.rootView = IslandBodyView(content: bodyContent(), onAction: { [weak self] id in self?.perform(id) })
        hostView?.appearance = NSAppearance(named: increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
        sensor?.orderFrontRegardless()
        if picture == .rest { canvas?.orderOut(nil) } else { canvas?.orderFrontRegardless() }
        if bodyVisible { body?.orderFrontRegardless() } else { body?.orderOut(nil) }
        syncMonitors()
        if machine.capture == .listening || machine.capture == .warming { syncMeterLink() }
        layoutAskRing(geometry, on: screen, reveal: reveal)
    }

    /// The runner's activity. The ring's 30 s clock starts when the first chat starts work and stops when none is left.
    func setAskActivity(_ activity: [String: AskRunner.Activity], now: Date = Date()) {
        askActivity = activity
        ringTask?.cancel()
        ringTask = nil
        if activity.isEmpty {
            askBusySince = nil
        } else {
            let since = askBusySince ?? now
            askBusySince = since
            let wait = since.addingTimeInterval(Self.askRingDelay).timeIntervalSince(now)
            if wait > 0 {
                ringTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    self?.refresh()
                }
            }
        }
        refresh()
    }

    /// The ring shows at rest only (closed island, no dictation, no notice) after 30 s of Ask work (D22).
    static func showsAskRing(
        busySince: Date?, now: Date, capture: IslandCapture, reveal: IslandReveal, dictationIdle: Bool
    ) -> Bool {
        guard let busySince, now.timeIntervalSince(busySince) >= askRingDelay else { return false }
        return capture == .rest && reveal == .closed && dictationIdle
    }

    private func layoutAskRing(_ geometry: NotchGeometry, on screen: NSScreen, reveal: IslandReveal) {
        guard
            Self.showsAskRing(
                busySince: askBusySince, now: Date(), capture: machine.capture, reveal: reveal,
                dictationIdle: dictation.state == .idle)
        else {
            hideAskRing()
            return
        }
        let writing = askActivity.values.contains { if case .writing = $0 { true } else { false } }
        let ring = AskWorkingRing(
            count: askActivity.count, writing: writing, reduceMotion: machine.reduceMotion,
            onOpen: { [weak self] in self?.openChats?() })
        let view = AnyView(
            ring.padding(.horizontal, HaloTokens.Spacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    UnevenRoundedRectangle(bottomTrailingRadius: HaloTokens.Radius.md)
                        .fill(HaloTokens.Color.islandHull.color)))
        if ringPanel == nil {
            let panel = makePanel(.zero)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: .darkAqua)
            panel.contentView = host
            ringPanel = panel
            ringHost = host
        } else {
            ringHost?.rootView = view
        }
        ringHost?.appearance = NSAppearance(
            named: increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
        let width = (ringHost?.fittingSize.width ?? 40).rounded(.up)
        let height = geometry.h
        ringPanel?.setFrame(
            NSRect(x: geometry.housing.maxX, y: screen.frame.maxY - height, width: width, height: height),
            display: false)
        ringPanel?.orderFrontRegardless()
        showsAskRing = true
    }

    private func hideAskRing() {
        ringPanel?.orderOut(nil)
        showsAskRing = false
    }

    private func canvasRect(screen: NSScreen) -> NSRect {
        let wing = wingWidth()
        var minX = sensorFrame.minX - wing
        var maxX = sensorFrame.maxX + wing
        var minY = sensorFrame.minY
        if bodyVisible {
            minX = min(minX, bodyFrame.minX)
            maxX = max(maxX, bodyFrame.maxX)
            minY = min(minY, bodyFrame.minY)
        }
        return NSRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, screen.frame.maxY - minY))
    }

    private func currentReveal() -> IslandReveal {
        if case .fault = machine.capture { return .notice }
        switch hover.phase {
        case .rest: return .closed
        case .peek: return .peek
        case .open: return .open
        }
    }

    private func picture(for reveal: IslandReveal) -> IslandLayerTree.Picture {
        switch machine.capture {
        case .rest, .hidden:
            if reveal == .peek { return hover.clickOnly ? .peekClickOnly : .peek }
            if reveal == .open { return .dialRest }
            return .rest
        case .warming: return reveal == .open ? .dialListening : .warming
        case .listening:
            if reveal == .open { return .dialListening }
            return machine.destination == .noInput ? .noInput : .listening
        case .paused: return .paused
        case .processing: return machine.reduceMotion ? .processingReduceMotion : .processing
        case .strike: return .strike
        case .fault: return .fault
        }
    }

    private func wingWidth() -> CGFloat {
        switch machine.capture {
        case .rest, .hidden: 0
        default: machine.elapsed >= 3_600 ? HaloTokens.Island.wingMeeting : HaloTokens.Island.wingCapturing
        }
    }

    private func bodySize(for reveal: IslandReveal) -> CGSize {
        if case .fault = machine.capture { return CGSize(width: BodyWidth.noticeFloor, height: BodyWidth.noticeHeight) }
        guard reveal == .open else { return .zero }
        let height = dialModel().bodyHeight
        return CGSize(width: BodyWidth.dialNeed, height: height)
    }

    private func bodyContent() -> IslandBodyView.Content {
        if let notice = currentNotice() { return .notice(notice.kind, notice.title, notice.action) }
        return .dial(dialModel())
    }

    private func currentNotice() -> Notice? {
        guard case .fault(let fault) = machine.capture else { return nil }
        let app = machine.appName ?? "the app"
        switch fault {
        case .couldNotType:
            return Notice(kind: .couldNotType, title: "Couldn't type into \(app).", action: "Paste", effect: .paste)
        case .pasteboardRejected:
            return Notice(
                kind: .couldNotType, title: "Couldn't write to the clipboard.", action: "Paste", effect: .paste)
        case .noField:
            let copy = NoticeKind.noFieldNotice(saved: noFieldSaved)
            let session = dictation.lastTranscript?.sessionID.map(DictationHistory.key)
            return Notice(
                kind: .noField, title: copy.title, action: copy.action,
                effect: noFieldSaved ? .open(session) : .paste)
        case .transcriptionFailed:
            return Notice(kind: .transcriptionFailed, title: "Couldn't transcribe.", action: "OK", effect: .dismiss)
        case .microphone:
            return Notice(kind: .microphone, title: "Microphone unavailable", action: "OK", effect: .dismiss)
        case .accessibility:
            return Notice(kind: .accessibility, title: "Halo can't type into apps yet", action: "OK", effect: .dismiss)
        case .heardNothing:
            return Notice(kind: .heardNothing, title: "Halo heard nothing.", action: "OK", effect: .dismiss)
        case .model:
            return Notice(
                kind: .transcriptionFailed, title: "The speech model isn't ready yet.", action: "OK", effect: .dismiss)
        case .recovered:
            return Notice(
                kind: .noField, title: FloatingBarNotice.recovered(count: recovered?.count ?? 1).message,
                action: "Open", effect: .open(recovered?.id))
        case .askReady:
            guard let ask = askNotices?.notice, ask.id == shownAskNoticeID else { return nil }
            return Notice(kind: .noField, title: ask.message, action: "Open", effect: .openAnswer(ask))
        case .personal:
            let notice = personal?.notice ?? .teachHaloNeedsSelection
            return Notice(
                kind: .noField, title: notice.message, action: notice.actionTitle ?? "OK",
                effect: notice.actionTitle == nil ? .dismiss : .personal)
        }
    }

    private func dialModel() -> DialModel {
        let capturing =
            Self.capturing(dictation.state) || machine.capture == .listening || machine.capture == .paused
            || machine.capture == .warming || machine.capture == .processing
        return DialModel(
            layout: capturing ? .capturing : .rest, showLastDictation: live.showLastDictation,
            hasLastDictation: dictation.lastTranscript != nil, increaseContrast: increaseContrast,
            chord: Self.chord(settings.key), stateLabel: machine.accessibilityValue,
            accessibilityValue: machine.accessibilityValue, lastText: dictation.lastTranscript?.text ?? "",
            hallmark: hallmarkText(), paused: machine.capture == .paused, quickAskAvailable: quickAsk != nil,
            quickAskChord: quickAsk?.chord())
    }

    private func hallmarkText() -> String {
        guard let lastLatency else { return "on this Mac · Parakeet" }
        return "on this Mac · Parakeet · \(TimerFormat.latency(lastLatency))"
    }

    private func caption() {
        let timer: String? = {
            guard machine.destination == .timer || machine.capture == .paused else { return nil }
            return TimerFormat.dictation(Int(machine.elapsed))
        }()
        let figure: NSAttributedString? = {
            guard machine.capture == .strike, machine.showLatency, let lastLatency else { return nil }
            return LatencyFigure.attributed(seconds: lastLatency)
        }()
        tree?.setCaption(timer: timer, figure: figure)
        guard machine.capture == .listening || machine.capture == .warming || machine.capture == .processing else {
            return
        }
        if machine.reduceMotion, machine.capture == .processing { tree?.setMeter(low: 1, high: 1) }
    }

    private var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    private func spring(for token: IslandMotionToken) -> IslandSpring? {
        if machine.reduceMotion { return nil }
        if hover.phase == .peek, machine.capture == .rest { return .detent }
        switch token {
        case .morph: return .morph
        case .retract: return .retract
        case .wingsLead: return .wingsLead
        case .land: return IslandSpring(duration: 0.18, bounce: 0)
        case .none, .quick, .reduceMotionFade: return nil
        }
    }

    private func currentSurface() -> HaloSurface {
        let pointer = pointerScreen()
        let builtIn = NSScreen.screens.first { NotchGeometry.live(screen: $0)?.allowsIsland == true }
        let selector = SurfaceSelector(
            preference: live.showHaloIn, modelIdentifier: Self.modelIdentifier(), longRunningCaptureActive: false)
        return selector.surface(
            pointerGeometry: pointer.flatMap { NotchGeometry.live(screen: $0) },
            builtInGeometry: builtIn.flatMap { NotchGeometry.live(screen: $0) },
            pointerIsBuiltIn: pointer?.frame == builtIn?.frame, clamshell: ClamshellState.read() == .closed)
    }

    private func pointerScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func pointerEnteredSensor() {
        menuIsOpen = Self.menuLayerOpen()
        if let screen = pointerScreen(), let geometry = NotchGeometry.live(screen: screen) {
            refreshClickOnly(geometry, screen: screen)
        }
        samplePointer(NSEvent.mouseLocation, buttons: NSEvent.pressedMouseButtons)
    }

    private func sensorClicked() {
        hover.click(at: Date().timeIntervalSinceReferenceDate)
        if let screen = pointerScreen(), let geometry = NotchGeometry.live(screen: screen) {
            layout(geometry, on: screen, spring: hover.phase == .open ? .settle : .retract)
        }
    }

    private func samplePointer(_ mouse: NSPoint, buttons: Int) {
        guard let screen = pointerScreen(), let geometry = NotchGeometry.live(screen: screen) else { return }
        let yFromTop = screen.frame.maxY - mouse.y
        let menuBottom = screen.frame.maxY - geometry.m
        let insideSensor = sensorFrame.contains(mouse)
        var keep = sensorFrame.insetBy(dx: -10, dy: -10)
        if bodyVisible { keep = keep.union(bodyFrame.insetBy(dx: -10, dy: -10)) }
        let sample = HoverGate.Sample(
            time: Date().timeIntervalSinceReferenceDate, location: CGPoint(x: mouse.x, y: yFromTop),
            insideSensor: insideSensor, insideKeepZone: keep.contains(mouse), pressedButtons: buttons,
            menuOpen: menuIsOpen, yBelowNotch: menuBottom - mouse.y)
        let before = hover.phase
        hover.handle(sample)
        if hover.phase != before {
            layout(geometry, on: screen, spring: spring(for: token))
        } else if bodyVisible {
            let inside = bodyFrame.contains(mouse)
            if inside, !noticeHovering { pointerEnteredNotice() }
            if !inside, noticeHovering { pointerLeftNotice() }
        }
    }

    private func refreshClickOnly(_ geometry: NotchGeometry, screen: NSScreen) {
        if geometry.menuBarAutoHides {
            hover.setClickOnly(true)
            return
        }
        hover.setClickOnly(true)
        probeGeneration += 1
        let generation = probeGeneration
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let frame = screen.frame
        let reader = axReader
        Task { @MainActor in
            let outcome = await reader.read(pid: pid) { () -> IslandFullScreenFact? in
                IslandFullScreenProbe.fact(pid: pid, screen: frame)
            }
            guard generation == self.probeGeneration else { return }
            let fact: IslandFullScreenFact
            switch outcome {
            case .value(let value): fact = value
            case .unknown: fact = .timeout
            }
            let click = IslandFullScreen.clickOnly(fact, menuBarAutoHides: false)
            self.hover.setClickOnly(click)
            if let screen = self.pointerScreen(), let geometry = NotchGeometry.live(screen: screen) {
                self.layout(geometry, on: screen, spring: nil)
            }
        }
    }

    private func syncMonitors() {
        let wanted = bodyVisible || HoverMonitors.installed(phase: hover.phase).global
        if wanted, globalMonitor == nil { installMonitors() }
        if !wanted { removeMonitors() }
    }

    private func installMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.monitor(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.monitor(event) }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func monitor(_ event: NSEvent) {
        if event.type == .leftMouseDown, hover.phase == .open {
            let point = NSEvent.mouseLocation
            let inside = sensorFrame.contains(point) || (bodyVisible && bodyFrame.contains(point))
            if !inside { hover.click(at: Date().timeIntervalSinceReferenceDate) }
        }
        samplePointer(NSEvent.mouseLocation, buttons: NSEvent.pressedMouseButtons)
    }

    private func beginHold() {
        holdTask?.cancel()
        let ending = strike.resolve(.dispatched)
        guard let offset = strike.closeOffset(for: ending) else { return }
        let milliseconds = Int((offset * 1_000).rounded())
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled, self.machine.capture == .strike else { return }
            self.strike.beginLanding()
            self.post(self.machine.handle(.holdFinished))
            self.refresh()
        }
    }

    private func armNotice() {
        noticeTask?.cancel()
        noticeHovering = false
        noticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, !self.noticeHovering else { return }
            self.dismissNotice()
        }
    }

    private func pointerEnteredNotice() {
        guard case .fault = machine.capture else { return }
        noticeHovering = true
        noticeTask?.cancel()
    }

    private func pointerLeftNotice() {
        guard noticeHovering else { return }
        noticeHovering = false
        noticeTask?.cancel()
        noticeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled, !self.noticeHovering else { return }
            self.dismissNotice()
        }
    }

    private func dismissNotice() {
        guard case .fault = machine.capture else { return }
        post(machine.handle(.noticeEnded))
        refresh()
    }

    private func armFocus() {
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            let start = ContinuousClock.now
            while self.dictation.hotkeyFocus == nil, start.duration(to: .now) < .milliseconds(100) {
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled else { return }
            guard self.machine.capture == .listening || self.machine.capture == .warming else { return }
            if let focus = self.dictation.hotkeyFocus {
                let field = focus.hasTextField && !focus.isSecure
                self.machine.savesToDictations = self.keepsDictations()
                self.noFieldSaved = self.machine.savesToDictations
                self.post(self.machine.handle(.focusResolved(hasField: field)))
            } else {
                self.post(self.machine.handle(.focusTimedOut))
            }
            self.refresh()
        }
    }

    private func armElapsed() {
        guard machine.capture == .listening || machine.capture == .warming else {
            elapsedTask?.cancel()
            elapsedTask = nil
            return
        }
        guard elapsedTask == nil else { return }
        let started = Date()
        elapsedTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                guard self.machine.capture == .listening || self.machine.capture == .warming else { return }
                let step = self.machine.handle(.tick(elapsed: Date().timeIntervalSince(started)))
                self.post(step)
                self.refresh()
            }
        }
    }

    private func syncMeterLink() {
        let liveCapture = machine.capture == .listening || machine.capture == .warming
        guard liveCapture, !meterLink.silencePaused else {
            meterLink.pause()
            return
        }
        ensureLink()
        meterLink.unpause()
    }

    private func ensureLink() {
        guard let sensorView else { return }
        if !meterLink.hasLink {
            meterLink.attach(to: sensorView, target: self, selector: #selector(tickMeter(_:)))
        }
        applyFrameCap()
    }

    private func applyFrameCap() {
        let cap: Float = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 120
        meterLink.setFrameCap(cap)
    }

    /// Side effects of a gate-open wake. The link itself is already unpaused by `IslandMeterLink`.
    private func noteGateOpened() {
        silenceCheck?.cancel()
        silenceCheck = nil
        guard machine.capture == .listening || machine.capture == .warming else {
            meterLink.pause()
            return
        }
        if machine.destination == .noInput { post(machine.handle(.silenceCleared)) }
        ensureLink()
        meterLink.unpause()
    }

    @objc private func tickMeter(_ sender: CADisplayLink) {
        let reading = dictation.meterReading
        let now = sender.timestamp
        if meterLink.ingest(reading: reading, timestamp: now) {
            armSilenceCheck()
            return
        }
        let dt = lastMeterTick.map { now - $0 } ?? (1.0 / 120)
        lastMeterTick = now
        let lowChanged = lowFollower.tick(target: Self.unit(reading.lowDBFS), dt: dt)
        let highChanged = highFollower.tick(target: Self.unit(reading.highDBFS), dt: dt)
        if lowChanged || highChanged {
            tree?.setMeter(low: CGFloat(lowFollower.value), high: CGFloat(highFollower.value))
        }
    }

    private func armSilenceCheck() {
        guard silenceCheck == nil else { return }
        silenceCheck = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2_200))
            guard !Task.isCancelled else { return }
            self.silenceCheck = nil
            let reading = self.dictation.meterReading
            guard reading.digitalSilence, self.machine.capture == .listening, self.machine.destination != .noInput
            else { return }
            self.post(self.machine.handle(.silence(microphone: self.microphone)))
            self.refresh()
        }
    }

    private func latencySeconds() -> Double? {
        guard let start = dictation.insertionTiming.keyReleaseHostTime,
            let end = dictation.insertionTiming.pasteDispatchHostTime, end > start
        else { return nil }
        let milliseconds = MachTimebase.live.milliseconds(from: start, to: end)
        guard milliseconds > 0 else { return nil }
        return Double(milliseconds) / 1_000
    }

    private func perform(_ id: String) {
        switch id {
        case "dictate": dictation.startFromMenu()
        case "repaste": dictation.pasteLast()
        case "copy": dictation.copyLast()
        case "record": break
        case "ask": quickAsk?.summon()
        case "mode": settings.keyBehavior = settings.keyBehavior == .hold ? .tap : .hold
        case "hide": dictation.setHideState(.hiddenUntilNextLaunch)
        case "pause": dictation.togglePause()
        case "insert": dictation.stop()
        case "cancel": dictation.cancelFromMenu()
        case "notice":
            switch currentNotice()?.effect {
            case .paste: dictation.pasteLast()
            case .open(let id): openDictations(id)
            case .openAnswer(let ask): askNotices?.open(ask)
            case .personal: personal?.action?()
            case .dismiss, nil: break
            }
            dismissNotice()
        default: break
        }
    }

    private static func capturing(_ state: DictationState) -> Bool {
        switch state {
        case .listening, .paused, .finalizing: true
        case .idle, .inserted, .failed: false
        }
    }

    private static func chord(_ key: DictationKey) -> String {
        switch key {
        case .fn: "Fn"
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        }
    }

    private static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 1 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        let units = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: units, as: UTF8.self)
    }

    private static func menuLayerOpen() -> Bool {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let popup = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return info.contains { ($0[kCGWindowLayer as String] as? Int) == popup }
    }

    private static func unit(_ db: Double) -> Double {
        let floor = MicrophoneCapture.floor
        let clamped = min(0, max(floor, db))
        return (clamped - floor) / (0 - floor)
    }
}
