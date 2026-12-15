import AppKit
import SwiftUI

/// The composer's row of attachment cards (composer spec R2.7, R2.8): one row that scrolls sideways and never wraps,
/// so its height is 0 or 72 and nothing else. Cards are added and removed one at a time: an existing card's view is
/// never rebuilt and never fades again; only a new card fades in (120 ms) and only a removed one fades out.
public struct AskCardStrip: NSViewRepresentable {
    let cards: [AskCardInput]
    let removable: Bool
    let appearance: AskAppearance
    let actions: AskCardActions

    /// 8 above the 64 pt cards.
    public static let openHeight: CGFloat = 72

    public static func height(for cards: [AskCardInput]) -> CGFloat { cards.isEmpty ? 0 : openHeight }

    public init(cards: [AskCardInput], removable: Bool, appearance: AskAppearance, actions: AskCardActions) {
        self.cards = cards
        self.removable = removable
        self.appearance = appearance
        self.actions = actions
    }

    public func makeNSView(context: Context) -> AskCardStripView {
        let view = AskCardStripView()
        view.update(cards: cards, removable: removable, appearance: appearance, actions: actions)
        return view
    }

    public func updateNSView(_ view: AskCardStripView, context: Context) {
        view.update(cards: cards, removable: removable, appearance: appearance, actions: actions)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: AskCardStripView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.bounds.width, height: Self.height(for: cards))
    }
}

/// The AppKit side of the strip: one hosting view per card, kept by card id.
public final class AskCardStripView: NSView {
    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private var views: [String: NSHostingView<AskPreviewCard>] = [:]
    private var order: [String] = []

    static let leadingInset: CGFloat = 16
    static let topInset: CGFloat = 8
    static let gap: CGFloat = 8
    static let fade: TimeInterval = 0.12
    /// An overflowing strip fades out over this width at each edge that hides a card, so a cut card reads as more.
    static let edgeFade: CGFloat = 16

    private let edgeMask = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = document
        scrollView.wantsLayer = true
        edgeMask.startPoint = CGPoint(x: 0, y: 0.5)
        edgeMask.endPoint = CGPoint(x: 1, y: 0.5)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        addSubview(scrollView)
        setAccessibilityElement(false)
        setAccessibilityLabel("Attachments")
    }

    required init?(coder: NSCoder) { nil }

    /// The view showing a card, for tests and for focus.
    func cardView(id: String) -> NSView? { views[id] }

    func update(cards: [AskCardInput], removable: Bool, appearance: AskAppearance, actions: AskCardActions) {
        let ids = cards.map(\.id)
        for id in order where !ids.contains(id) {
            if let view = views.removeValue(forKey: id) { fadeOut(view, reduceMotion: appearance.reduceMotion) }
        }
        for card in cards {
            let root = AskPreviewCard(card: card, removable: removable, appearance: appearance, actions: actions)
            if let view = views[card.id] {
                view.rootView = root
            } else {
                let view = NSHostingView(rootView: root)
                view.frame.size = Self.frameSize(card, removable: removable)
                views[card.id] = view
                document.addSubview(view)
                fadeIn(view, reduceMotion: appearance.reduceMotion)
            }
        }
        order = ids
        layoutCards(cards, removable: removable)
    }

    /// A removable card's view leaves room above and after it for the Remove badge, so the badge is clickable.
    static func frameSize(_ card: AskCardInput, removable: Bool) -> CGSize {
        let room = removable ? AskPreviewCard.badgeRoom : 0
        return CGSize(width: card.size.width + room, height: card.size.height + room)
    }

    public override func layout() {
        super.layout()
        scrollView.frame = bounds
        document.frame.size.height = bounds.height
        updateEdgeFade()
    }

    @objc private func clipBoundsChanged() { updateEdgeFade() }

    /// The fades the strip shows now: leading when scrolled past the first card, trailing when cards lie beyond the end.
    var edgeFades: (leading: Bool, trailing: Bool) {
        let visible = scrollView.contentView.bounds
        let content = document.frame.width
        return (visible.minX > 0.5, content - visible.maxX > 0.5)
    }

    private func updateEdgeFade() {
        let fades = edgeFades
        guard fades.leading || fades.trailing, bounds.width > Self.edgeFade * 2 else {
            scrollView.layer?.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let edge = NSNumber(value: Double(Self.edgeFade / bounds.width))
        let opaque = NSColor.black.cgColor
        let clear = NSColor.clear.cgColor
        edgeMask.colors = [fades.leading ? clear : opaque, opaque, opaque, fades.trailing ? clear : opaque]
        edgeMask.locations = [0, edge, NSNumber(value: 1 - edge.doubleValue), 1]
        edgeMask.frame = scrollView.layer?.bounds ?? bounds
        scrollView.layer?.mask = edgeMask
        CATransaction.commit()
    }

    private func layoutCards(_ cards: [AskCardInput], removable: Bool) {
        let room = removable ? AskPreviewCard.badgeRoom : 0
        var x = Self.leadingInset
        for card in cards {
            guard let view = views[card.id] else { continue }
            view.frame = NSRect(
                origin: NSPoint(x: x, y: Self.topInset - room), size: Self.frameSize(card, removable: removable))
            x += card.size.width + Self.gap
        }
        document.frame.size = NSSize(
            width: max(x - Self.gap + Self.leadingInset, bounds.width), height: AskCardStrip.openHeight)
        if let last = cards.last, let view = views[last.id] { document.scrollToVisible(view.frame) }
        updateEdgeFade()
    }

    private func fadeIn(_ view: NSView, reduceMotion: Bool) {
        guard !reduceMotion else { return }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fade
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = 1
        }
    }

    private func fadeOut(_ view: NSView, reduceMotion: Bool) {
        guard !reduceMotion else {
            view.removeFromSuperview()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fade
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { view.removeFromSuperview() }
        }
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
