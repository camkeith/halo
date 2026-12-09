import AppKit
import HaloUI

/// A window whose mouse handling the hit test flips (`NotchPanel`, or a test's fake).
@MainActor protocol NotchMouseTarget: AnyObject {
    var ignoresMouseEvents: Bool { get set }
}

/// The pointer in global AppKit coordinates (origin bottom-left) and the pressed buttons.
struct NotchPointer: Equatable {
    var location: CGPoint
    var buttons: Int

    @MainActor static func live() -> NotchPointer {
        NotchPointer(location: NSEvent.mouseLocation, buttons: NSEvent.pressedMouseButtons)
    }
}

/// While a shape shows, a local and a global monitor test the cached click path minus the covered bands.
/// Capture's hover growth keeps the base click path and uses the larger path only to retain hover. The monitors
/// flip the panel's `ignoresMouseEvents` only when the answer changes. The same test runs without an event
/// (`retest`) at every target-shape commit, at settle, when `BodyClickGate` opens and after a gaps refresh; those
/// re-tests never reach the hover gate. At rest nothing is installed: only the sensor takes events.
@MainActor final class NotchHitTester {
    /// One pointer event the monitors saw, in global coordinates.
    struct Event: Equatable {
        enum Kind: Equatable { case moved, leftDown, rightDown, dragged }
        var kind: Kind
        var pointer: NotchPointer
    }

    /// Installs the monitors and returns their tokens; tests count them.
    struct Monitors {
        var install: @MainActor (@escaping @MainActor (Event) -> Void) -> [Any]
        var remove: @MainActor ([Any]) -> Void

        static var live: Monitors {
            Monitors(
                install: { handler in
                    let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged]
                    let forward: (NSEvent) -> Void = { event in
                        guard let kind = Event.Kind(event.type, control: event.modifierFlags.contains(.control))
                        else { return }
                        MainActor.assumeIsolated { handler(Event(kind: kind, pointer: .live())) }
                    }
                    var tokens: [Any] = []
                    if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: forward) {
                        tokens.append(global)
                    }
                    if let local = NSEvent.addLocalMonitorForEvents(
                        matching: mask,
                        handler: { event in
                            forward(event)
                            return event
                        })
                    {
                        tokens.append(local)
                    }
                    return tokens
                },
                remove: { tokens in tokens.forEach(NSEvent.removeMonitor) })
        }
    }

    private weak var target: NotchMouseTarget?
    private let pointer: @MainActor () -> NotchPointer
    private let monitors: Monitors
    private var tokens: [Any] = []
    private var path: CGPath?
    private var hoverPath: CGPath?
    private var bands: [CGRect] = []
    private var metrics: NotchMetrics?
    /// Forwards every monitored event to the renderer, after the hit test ran for it.
    var onEvent: (@MainActor (Event, HoverGate.Region) -> Void)?

    init(
        target: NotchMouseTarget?, pointer: @escaping @MainActor () -> NotchPointer = { .live() },
        monitors: Monitors = .live
    ) {
        self.target = target
        self.pointer = pointer
        self.monitors = monitors
        target?.ignoresMouseEvents = true
    }

    /// Whether the event monitors run (only while a shape shows).
    var monitorsInstalled: Bool { !tokens.isEmpty }

    #if DEBUG
        var eventMonitorCount: Int { tokens.count }
    #endif

    /// The shape now targeted, in shape-local coordinates (nil at rest), with its covered bands. Installs or removes
    /// the monitors and re-tests the still pointer.
    func setShape(_ shape: NotchShape?, bands: [CGRect], metrics: NotchMetrics, clickShape: NotchShape? = nil) {
        self.metrics = metrics
        self.bands = bands
        if let shape {
            let silhouette = Self.path(shape, metrics: metrics)
            path = clickShape.map { Self.path($0, metrics: metrics) } ?? silhouette
            hoverPath = clickShape == nil ? nil : silhouette
            if tokens.isEmpty {
                tokens = monitors.install { [weak self] event in self?.handle(event) }
            }
        } else {
            path = nil
            hoverPath = nil
            if !tokens.isEmpty {
                monitors.remove(tokens)
                tokens = []
            }
        }
        retest()
    }

    /// The covered bands changed (a gaps refresh): re-test without an event.
    func setBands(_ bands: [CGRect]) {
        self.bands = bands
        retest()
    }

    /// The event-free re-test: reads the pointer and flips hit-testing only. It never arms the hover gate.
    func retest() {
        apply(contains(pointer().location))
    }

    private static func path(_ shape: NotchShape, metrics: NotchMetrics) -> CGPath {
        SilhouettePath.make(w: shape.w, d: shape.d, e: shape.e, r: shape.r, metrics: metrics)
    }

    /// True when a global point is inside the click target and outside every covered band.
    func contains(_ global: CGPoint) -> Bool {
        guard let path, let local = local(global) else { return false }
        return SilhouettePath.contains(local, in: path, excluding: bands)
    }

    /// The grown capture silhouette retains hover without taking clicks in the added area.
    func retainsCaptureHover(at global: CGPoint) -> Bool {
        guard let path = hoverPath ?? path, let local = local(global) else { return false }
        return SilhouettePath.contains(local, in: path, excluding: bands)
    }

    /// True when a global point lies in a covered band (click-through, never a target).
    func inBand(_ global: CGPoint) -> Bool {
        guard path != nil, let local = local(global) else { return false }
        return bands.contains { $0.contains(local) }
    }

    /// The keep zone: the target path's bounds plus 10 pt (report 17 §3.5).
    func inKeepZone(_ global: CGPoint) -> Bool {
        guard let path, let local = local(global) else { return false }
        return path.boundingBoxOfPath.insetBy(dx: -10, dy: -10).contains(local)
    }

    /// Shape-local coordinates: origin on the notch axis at the screen's top edge, y down.
    func local(_ global: CGPoint) -> CGPoint? {
        guard let metrics else { return nil }
        return CGPoint(x: global.x - metrics.cx, y: metrics.top - global.y)
    }

    func region(at point: CGPoint) -> HoverGate.Region {
        if contains(point) { return .target }
        if inBand(point) { return .coveredBand }
        return inKeepZone(point) ? .keepZone : .outside
    }

    private func handle(_ event: Event) {
        let region = region(at: event.pointer.location)
        apply(region == .target)
        onEvent?(event, region)
    }

    private func apply(_ inside: Bool) {
        guard let target, target.ignoresMouseEvents == inside else { return }
        target.ignoresMouseEvents = !inside
    }
}

extension NotchHitTester.Event.Kind {
    /// A Control-click is a secondary click (D12).
    init?(_ type: NSEvent.EventType, control: Bool = false) {
        switch type {
        case .mouseMoved: self = .moved
        case .leftMouseDown: self = control ? .rightDown : .leftDown
        case .rightMouseDown: self = .rightDown
        case .leftMouseDragged: self = .dragged
        default: return nil
        }
    }
}
