import AppKit
import HaloPlatform
import HaloUI
import SwiftUI

/// Ask's working ring beside the closed notch (add-ask D22): after 30 s of Ask work, while the notch is the
/// dictation surface and draws nothing (no dictation, notice, dial or hover shape), a small black wing on the
/// housing's trailing edge shows `AskWorkingRing`. A click opens the chat list. It is never a notification: the
/// answer itself arrives as an app toast (`AskNotices`).
@MainActor final class AskRingPresenter {
    static let delay: TimeInterval = 30

    private weak var host: IslandHost?
    private var activity: [String: AskRunner.Activity] = [:]
    private(set) var busySince: Date?
    private var timer: Task<Void, Never>?
    private var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private let now: () -> Date
    /// Opens Ask's chat list in the main window; the ring's click.
    var openChats: () -> Void = {}
    /// Whether the ring is drawn now (tests read it).
    private(set) var isShown = false

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func attach(_ host: IslandHost) {
        self.host = host
        host.onRender = { [weak self] in self?.sync() }
    }

    /// The runner's activity. The 30 s clock starts when the first chat starts work and stops when none is left.
    func setActivity(_ next: [String: AskRunner.Activity]) {
        activity = next
        timer?.cancel()
        timer = nil
        if next.isEmpty {
            busySince = nil
        } else {
            let since = busySince ?? now()
            busySince = since
            let wait = since.addingTimeInterval(Self.delay).timeIntervalSince(now())
            if wait > 0 {
                timer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    self?.sync()
                }
            }
        }
        sync()
    }

    /// The ring shows only after 30 s of work, with the notch as the surface, shown, unlocked, idle and closed.
    static func shows(
        busySince: Date?, now: Date, surface: HaloSurface, hide: CaptureHideState, locked: Bool,
        state: DictationState, notchClosed: Bool
    ) -> Bool {
        guard let busySince, now.timeIntervalSince(busySince) >= delay else { return false }
        return surface == .island && hide == .shown && !locked && state == .idle && notchClosed
    }

    func sync() {
        guard let host, let metrics = host.snapshot.metrics,
            Self.shows(
                busySince: busySince, now: now(), surface: host.snapshot.surface, hide: host.snapshot.hide,
                locked: host.snapshot.locked, state: host.snapshot.state,
                notchClosed: host.committed == nil || host.committed == .rest)
        else {
            hide()
            return
        }
        show(metrics: metrics, reduceMotion: host.snapshot.reduceMotion, highContrast: host.snapshot.increaseContrast)
    }

    private func show(metrics: NotchMetrics, reduceMotion: Bool, highContrast: Bool) {
        let writing = activity.values.contains { if case .writing = $0 { true } else { false } }
        let ring = AskWorkingRing(
            count: activity.count, writing: writing, reduceMotion: reduceMotion,
            onOpen: { [weak self] in self?.openChats() })
        let view = AnyView(
            ring.padding(.horizontal, HaloTokens.Spacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    UnevenRoundedRectangle(bottomTrailingRadius: HaloTokens.Radius.md)
                        .fill(HaloTokens.Color.islandHull.color)))
        let panel = self.panel ?? makePanel(view)
        hosting?.rootView = view
        hosting?.appearance = NSAppearance(named: highContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
        let width = (hosting?.fittingSize.width ?? 40).rounded(.up)
        let housing = metrics.housing
        panel.setFrame(NSRect(x: housing.maxX, y: housing.minY, width: width, height: housing.height), display: false)
        panel.orderFrontRegardless()
        isShown = true
    }

    private func makePanel(_ view: AnyView) -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: IslandPanelSpec.level)
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.sharingType = .none
        let hosting = NSHostingView(rootView: view)
        panel.contentView = hosting
        self.hosting = hosting
        self.panel = panel
        return panel
    }

    private func hide() {
        guard isShown || panel?.isVisible == true else { return }
        panel?.orderOut(nil)
        isShown = false
    }
}
