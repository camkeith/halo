import AppKit
import HaloUI
import QuartzCore
import SwiftUI

/// The notch island's one window (improve-notch-island D5, report 17 §2.5): a borderless non-activating panel at
/// level 27 whose frame is set once per metrics change, centred on the notch axis and hanging from the screen's
/// top edge. Its content is `NotchPanelContent`; a housing-sized `NotchSensorWindow` is the only other window.
/// It never becomes key or main, never moves and takes the mouse only where the shape is (`NotchHitTester`).
final class NotchPanel: NSPanel {
    let content: NotchPanelContent

    override var canBecomeKey: Bool { IslandPanelSpec.canBecomeKey }
    override var canBecomeMain: Bool { IslandPanelSpec.canBecomeMain }

    init(
        metrics: NotchMetrics, level: @escaping @MainActor () -> Double, actions: NotchContentActions,
        meterActivity: NotchMeterActivity? = nil
    ) {
        content = NotchPanelContent(metrics: metrics, level: level, actions: actions, meterActivity: meterActivity)
        super.init(
            contentRect: IslandPanelSpec.panelFrame(metrics: metrics), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        // AppKit resets the window level when the floating flag changes.
        self.level = NSWindow.Level(rawValue: IslandPanelSpec.level)
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        ignoresMouseEvents = true
        allowsToolTipsWhenApplicationIsInactive = true
        acceptsMouseMovedEvents = true
        // A request only: ScreenCaptureKit can still capture the panel (D5, R18). Hide While Presenting protects.
        sharingType = Self.overlayRequested ? .readOnly : .none
        contentView = content
    }

    /// Never moved or resized by AppKit: the frame is the metrics' (D5).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// New metrics (screen parameters, wake, Space): the frame and the content's layers. Never per frame.
    func update(metrics: NotchMetrics) {
        setFrame(IslandPanelSpec.panelFrame(metrics: metrics), display: false)
        content.update(metrics: metrics)
    }

    /// `-HaloNotchOverlay YES` (Debug only): the panel can be captured, so the screenshot axis check sees it.
    static var overlayRequested: Bool {
        #if DEBUG
            UserDefaults.standard.bool(forKey: "HaloNotchOverlay")
        #else
            false
        #endif
    }
}

/// The panel's one flipped content view (D5): origin at the panel's top-left, y down, so the only transform from
/// shape-local coordinates is `NotchHullLayer.transform`, `translate(Pw/2, 0)`. The hull draws in a plain sublayer
/// below the SwiftUI content, which is masked by the hull's own mask path, so content never leaves the black.
/// Tests build it without a window (`NotchLivePathRenderTests`).
final class NotchPanelContent: NSView {
    let hull: NotchHullLayer
    let host: NotchHostingView
    private let hullView = NotchHullView()
    private(set) var metrics: NotchMetrics
    private let level: @MainActor () -> Double
    private let actions: NotchContentActions
    private let meterActivity: NotchMeterActivity?
    #if DEBUG
        private var overlay: NotchOverlay?
    #endif

    init(
        metrics: NotchMetrics, level: @escaping @MainActor () -> Double, actions: NotchContentActions,
        meterActivity: NotchMeterActivity? = nil
    ) {
        self.metrics = metrics
        self.level = level
        self.actions = actions
        self.meterActivity = meterActivity
        hull = NotchHullLayer(metrics: metrics)
        host = NotchHostingView(
            rootView: NotchContentView(
                state: NotchContentState(metrics: metrics, shape: .rest), level: level, actions: actions))
        super.init(frame: CGRect(origin: .zero, size: IslandPanelSpec.panelSize(metrics: metrics)))
        wantsLayer = true
        hullView.frame = bounds
        hullView.wantsLayer = true
        hullView.layer?.addSublayer(hull.root)
        addSubview(hullView)
        host.frame = bounds
        host.wantsLayer = true
        host.appearance = NSAppearance(named: .darkAqua)
        host.layer?.mask = hull.mask
        addSubview(host)
        #if DEBUG
            if NotchPanel.overlayRequested { overlay = NotchOverlay(in: self) }
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    func update(metrics: NotchMetrics) {
        self.metrics = metrics
        let size = IslandPanelSpec.panelSize(metrics: metrics)
        setFrameSize(size)
        hullView.frame = CGRect(origin: .zero, size: size)
        host.frame = CGRect(origin: .zero, size: size)
        hull.update(metrics: metrics)
    }

    /// The renderer's one layout call: the content state and the hull's target in one transaction. Content first,
    /// then the hull keyframes, so a committed frame never shows one without the other (D11).
    func show(_ state: NotchContentState, target: NotchShape, spring: IslandSpring?, at time: TimeInterval) {
        CATransaction.begin()
        host.rootView = NotchContentView(state: state, level: level, actions: actions, meterActivity: meterActivity)
        host.stateValue = state.accessibilityValue
        host.membraneOnly = state.membraneOnly
        host.appearance = NSAppearance(named: state.increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
        hull.setIncreaseContrast(state.increaseContrast)
        hull.setLowerEdge(state.lowerEdge, highContrast: state.increaseContrast)
        if !state.fadesReadyWings { clearReadyFade() }
        // Timer and state changes must not interrupt or restart an in-flight hull transition.
        if target != hull.target || hull.hull.path == nil {
            let keyframes = hull.apply(
                target, spring: spring, crossFade: state.reduceMotion,
                edgeFollowsSwell: state.membraneOnly && state.increaseContrast, at: time)
            if state.fadesReadyWings, let keyframes { fadeReadyWings(state, along: keyframes) }
        }
        #if DEBUG
            overlay?.update(metrics: metrics, target: target)
        #endif
        CATransaction.commit()
    }

    private func fadeReadyWings(_ state: NotchContentState, along keyframes: NotchKeyframes) {
        guard let layer = host.layer, let first = keyframes.shapes.first, keyframes.duration > 0 else { return }
        let edge = metrics.n / 2
        let clearance = state.readyWingClearance
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        // Reach zero on the frame before clipping. Both tracks use the same sample clock.
        fade.values = keyframes.shapes.indices.map { index in
            let next = keyframes.shapes[min(index + 1, keyframes.shapes.count - 1)]
            return Double(RiderFade.opacity(d: next.w - edge, d0: first.w - edge, g: clearance))
        }
        fade.keyTimes = keyframes.times.map { NSNumber(value: $0 / keyframes.duration) }
        fade.duration = keyframes.duration
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        layer.add(fade, forKey: "readyLanding")
    }

    private func clearReadyFade() {
        guard let layer = host.layer, layer.opacity != 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "readyLanding")
        layer.opacity = 1
        CATransaction.commit()
    }

    /// An ordered-out panel must not retain its previous controls or private words.
    func clearContent() {
        clearReadyFade()
        host.rootView = NotchContentView(
            state: NotchContentState(metrics: metrics, shape: .rest), level: level, actions: actions)
        host.stateValue = ""
    }
}

/// Hosts the hull's root layer; it has no subviews, so AppKit never reorders its sublayers.
final class NotchHullView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The SwiftUI content. Clicks wait for `BodyClickGate`; a closed gate swallows them, so a click on a control that
/// is still arriving never falls through to the app underneath (D9).
final class NotchHostingView: NSHostingView<NotchContentView> {
    var acceptsClicks = false
    /// The panel's one accessibility group, "Halo", whose value is the state (report 17 §6.1): "Listening, into
    /// Slack", a notice's title. Set with each frame; pointer-only reveals post nothing.
    var stateValue = ""
    /// Only the notch membrane is drawn (add-notch-membrane M13): the panel hangs over other apps while the pointer
    /// rests in the band, so it is no accessibility element and exposes no children. Its content then has no body, so
    /// it has no tooltips either.
    var membraneOnly = false {
        didSet {
            guard membraneOnly != oldValue else { return }
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
    }

    override func isAccessibilityElement() -> Bool { !membraneOnly }
    override func accessibilityChildren() -> [Any]? { membraneOnly ? [] : super.accessibilityChildren() }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Halo" }
    override func accessibilityValue() -> Any? { stateValue }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard acceptsClicks else { return frame.contains(point) ? self : nil }
        return super.hitTest(point)
    }

    /// A Control-click is the monitors' secondary click (the status menu at the notch, D12), never a control's.
    override func mouseDown(with event: NSEvent) {
        guard acceptsClicks, !event.modifierFlags.contains(.control) else { return }
        super.mouseDown(with: event)
    }
}

/// The only pointer source at rest (D6): an N × H window over the housing, alpha 0.01, level 27, with one
/// `.activeAlways` tracking area. It registers no dragged types, so a drag never wakes the notch.
final class NotchSensorWindow: NSPanel {
    let sensor = NotchSensorView()

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(metrics: NotchMetrics) {
        super.init(
            contentRect: IslandPanelSpec.sensorRect(metrics: metrics), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: IslandPanelSpec.level)
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        hasShadow = false
        isOpaque = false
        animationBehavior = .none
        backgroundColor = HaloTokens.Color.islandHull.nsColor.withAlphaComponent(IslandPanelSpec.sensorAlpha)
        sharingType = .none
        unregisterDraggedTypes()
        contentView = sensor
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func update(metrics: NotchMetrics) {
        setFrame(IslandPanelSpec.sensorRect(metrics: metrics), display: false)
    }
}

/// The sensor's tracking area forwards entry and motion for hover intent, clicks for the dial, and secondary clicks
/// for the status menu at the notch.
final class NotchSensorView: NSView {
    var onEnter: (() -> Void)?
    var onMove: (() -> Void)?
    var onClick: (() -> Void)?
    var onSecondaryClick: ((NSEvent) -> Void)?

    /// Added once: `.inVisibleRect` follows the size, and macOS 27.3 calls `updateTrackingAreas()` only once the pointer
    /// is in the window, so an area added there is missing at rest.
    override init(frame: NSRect) {
        super.init(frame: frame)
        let options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseMoved(with event: NSEvent) { onMove?() }
    override func mouseExited(with event: NSEvent) { onMove?() }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onSecondaryClick?(event) } else { onClick?() }
    }
    override func rightMouseDown(with event: NSEvent) { onSecondaryClick?(event) }
}

/// The approach window (add-notch-membrane M1): the housing plus the 72 pt band on the left, right and bottom, at
/// level 27, behind the hull panel and the sensor. It never takes a click (`ignoresMouseEvents` is set once and never
/// changed), but its one tracking area still sees the pointer moving inside it, which the spike measured to cost
/// nothing while the pointer is still or elsewhere. Its fill is the hull at `approachAlpha`: a `.clear` window loses
/// most tracking events.
final class NotchApproachWindow: NSPanel {
    let approach = NotchApproachView()

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(metrics: NotchMetrics) {
        super.init(
            contentRect: IslandPanelSpec.approachRect(metrics: metrics), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: IslandPanelSpec.level)
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        hasShadow = false
        isOpaque = false
        animationBehavior = .none
        ignoresMouseEvents = true
        backgroundColor = HaloTokens.Color.islandHull.nsColor.withAlphaComponent(IslandPanelSpec.approachAlpha)
        sharingType = .none
        unregisterDraggedTypes()
        contentView = approach
    }

    /// Clicks always pass through; nothing may turn that off.
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { super.ignoresMouseEvents = true }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func update(metrics: NotchMetrics) {
        setFrame(IslandPanelSpec.approachRect(metrics: metrics), display: false)
    }
}

/// The approach window's tracking area: motion is a membrane sample; an exit only asks the renderer to read the
/// pointer once (the hull panel and the sensor sit in front of it, so an exit is not a band exit). Entry is never
/// motion: a window ordered in under a still pointer must not grow a swell (M6).
final class NotchApproachView: NSView {
    var onMove: (() -> Void)?
    var onExit: (() -> Void)?

    /// Added once, for the same reason as the sensor's.
    override init(frame: NSRect) {
        super.init(frame: frame)
        let options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseMoved(with event: NSEvent) { onMove?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}
