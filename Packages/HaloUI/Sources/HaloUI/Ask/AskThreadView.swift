import AppKit
import SwiftUI

/// A turn keeps its place when one of its versions is selected. Each version has separate owner and reply rows.
public struct AskThreadRow {
    public enum Side: Hashable { case owner, reply }
    public struct ID: Hashable {
        public let version: String
        public let side: Side
    }
    public let id: ID
    public let turn: String
    public let label: String
    public let accessibilityStatus: String?
    public let finished: Bool
    /// Number of committed Markdown blocks. Growing text in the open block leaves this unchanged.
    public let completedBlockCount: Int
    fileprivate let content: AnyView

    public init(
        turn: String, version: String, side: Side, label: String, accessibilityStatus: String? = nil,
        finished: Bool = false, completedBlockCount: Int = 0,
        @ViewBuilder content: () -> some View
    ) {
        self.id = .init(version: version, side: side)
        self.turn = turn
        self.label = label
        self.accessibilityStatus = accessibilityStatus
        self.finished = finished
        self.completedBlockCount = completedBlockCount
        self.content = AnyView(content())
    }
}

private final class ThreadDocument: NSView {
    override var isFlipped: Bool { true }
}

private struct ThreadRowBody: View {
    let content: AnyView
    let width: CGFloat
    var body: some View {
        content.frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .transaction { $0.animation = nil }
    }
}

private final class ThreadRowHost: NSHostingView<ThreadRowBody> {
    var remeasure: (() -> Void)?
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        remeasure?()
    }
}

/// The owner updates rows on the main actor and calls setComposerInset in the composer's layout pass.
@MainActor public final class AskThreadView: NSScrollView, @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate
{
    private let document = ThreadDocument()
    private var rows: [AskThreadRow] = []
    private var hosts: [AskThreadRow.ID: ThreadRowHost] = [:]
    private var dirty: Set<AskThreadRow.ID> = []
    private var revealFrom: [AskThreadRow.ID: CGFloat] = [:]
    private var revealStart: TimeInterval?
    private var revealTimer: Timer?
    private var savedAnchor: (AskThreadRow.ID, CGFloat)?
    private var anchoredEnd: CGFloat?
    private var requestedReveal: String?
    private var revealedVersion: String?
    private var lastWidth: CGFloat = -1
    var onInsert: ((NSView) -> Void)?
    private var layingOut = false
    private var settings = AskAppearance()
    private(set) var pinned = true
    private var composerInset: CGFloat = 0
    private weak var fieldHandle: AskComposerFieldHandle?
    private weak var field: AskComposerTextView?
    private var readLatestAction: NSAccessibilityCustomAction?

    private lazy var jump: NSButton = {
        let button = NSButton(
            image: NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)!,
            target: self, action: #selector(jumpToLatest))
        button.bezelStyle = .circular
        button.setAccessibilityLabel("Jump to latest")
        button.toolTip = "Jump to latest (⌘↓)"
        button.isHidden = true
        return button
    }()

    public override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = false
        verticalScrollElasticity = .none
        documentView = document
        addSubview(jump)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsDidChange),
            name: NSView.boundsDidChangeNotification, object: contentView)
        // AppKit emits this only after owner-initiated scrolling, including scroller drags and legacy mice.
        NotificationCenter.default.addObserver(
            self, selector: #selector(recordOwnerPosition),
            name: NSScrollView.didLiveScrollNotification, object: self)
        setAccessibilityLabel("Conversation")
    }

    required init?(coder: NSCoder) { nil }

    public func update(rows next: [AskThreadRow], appearance: AskAppearance, revealing versionID: String? = nil) {
        if requestedReveal != versionID {
            requestedReveal = versionID
            revealedVersion = nil
        }
        let old = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let previousOwners = Dictionary(
            uniqueKeysWithValues: rows.filter { $0.id.side == .owner }.map { ($0.turn, $0.id) })
        // Capture against the old layout, before removing the branch that supplied this turn's screen position.
        for row in next where row.id.side == .owner {
            if let prior = previousOwners[row.turn], prior != row.id, let frame = hosts[prior]?.frame {
                savedAnchor = (row.id, frame.minY - contentView.bounds.minY)
                break
            }
        }
        if !rows.isEmpty && !next.isEmpty && !next.contains(where: { previousOwners[$0.turn] != nil }) {
            pinned = true
            savedAnchor = nil
            anchoredEnd = nil
        }
        settings = appearance
        let ids = Set(next.map(\.id))
        for id in hosts.keys.filter({ !ids.contains($0) }) {
            hosts.removeValue(forKey: id)?.removeFromSuperview()
            revealFrom[id] = nil
        }
        if appearance.reduceMotion || savedAnchor != nil { stopReveal() }
        for row in next where row.id.side == .reply {
            guard let previous = old[row.id],
                (row.finished && !previous.finished) || row.completedBlockCount > previous.completedBlockCount
            else { continue }
            if !appearance.reduceMotion, let host = hosts[row.id] {
                revealFrom[row.id] = host.frame.height
                revealStart = ProcessInfo.processInfo.systemUptime
            }
        }
        rows = next
        dirty = ids
        if next.isEmpty {
            pinned = true
            anchoredEnd = nil
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateFieldAction()
    }

    /// Main window: composer height plus 40 pt. Passing nil detaches a previous host's field.
    public func setComposerInset(_ inset: CGFloat, field handle: AskComposerFieldHandle?) {
        if fieldHandle !== handle, fieldHandle?.thread === self { fieldHandle?.thread = nil }
        fieldHandle = handle
        if window != nil { handle?.thread = self }
        syncField()
        guard composerInset != max(0, inset) else { return }
        composerInset = max(0, inset)
        contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: composerInset, right: 0)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    public override func layout() {
        super.layout()
        guard !layingOut, contentSize.width > 0, contentSize.height > 0 else { return }
        layingOut = true
        syncField()
        defer { layingOut = false }
        let available = contentView.bounds.width
        let width = min(HaloTokens.Layout.readingMeasure, max(0, available - 2 * HaloTokens.Layout.contentInset))
        guard width > 0 else { return }
        if lastWidth != width {
            if !pinned, savedAnchor == nil {
                let top = contentView.bounds.minY
                if let row = rows.first(where: { (hosts[$0.id]?.frame.maxY ?? 0) > top }),
                    let frame = hosts[row.id]?.frame
                {
                    savedAnchor = (row.id, frame.minY - top)
                }
            }
            dirty.formUnion(rows.map(\.id))
            stopReveal()
            lastWidth = width
        }
        let x = (available - width) / 2
        var y: CGFloat = 0
        let progress = min(1, (ProcessInfo.processInfo.systemUptime - (revealStart ?? 0)) / HaloTokens.Motion.detent)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            for (index, row) in rows.enumerated() {
                if index > 0 { y += row.id.side == .owner ? 32 : 8 }
                let isNew = hosts[row.id] == nil
                let body = ThreadRowBody(content: row.content, width: width)
                let host = hosts[row.id] ?? ThreadRowHost(rootView: body)
                if dirty.contains(row.id), !isNew { host.rootView = body }
                let target = ceil(host.fittingSize.height)
                let start = revealFrom[row.id] ?? target
                let height = start < target ? start + (target - start) * (1 - pow(1 - progress, 3)) : target
                host.frame = NSRect(x: x, y: y, width: width, height: height)
                if isNew {
                    hosts[row.id] = host
                    host.clipsToBounds = true
                    host.setAccessibilityElement(true)
                    host.setAccessibilityRole(.group)
                    host.remeasure = { [weak self] in
                        guard let self, !layingOut else { return }
                        needsLayout = true
                    }
                    if !settings.reduceMotion { host.alphaValue = 0 }
                    document.addSubview(host)
                    onInsert?(host)
                    if !settings.reduceMotion {
                        NSAnimationContext.runAnimationGroup { fade in
                            fade.duration = 0.12
                            host.animator().alphaValue = 1
                        }
                    }
                }
                host.setAccessibilityLabel(row.label)
                host.setAccessibilityValue(row.accessibilityStatus)
                y += height
            }
            dirty.removeAll()
            document.frame = NSRect(x: 0, y: 0, width: available, height: y)
            if let version = requestedReveal, revealedVersion != version,
                let match = hosts[.init(version: version, side: .reply)] ?? hosts[.init(version: version, side: .owner)]
            {
                revealedVersion = version
                pinned = false
                savedAnchor = nil
                anchoredEnd = nil
                scrollTo(match.frame.minY)
            } else if let (id, offset) = savedAnchor, let frame = hosts[id]?.frame {
                scrollTo(frame.minY - offset)
                savedAnchor = nil
                anchoredEnd = endY
            } else if pinned, anchoredEnd != endY {
                anchoredEnd = nil
                scrollTo(endY)
            }
        }
        if progress < 1 && !revealFrom.isEmpty {
            if revealTimer == nil {
                revealTimer = Timer.scheduledTimer(
                    timeInterval: 1 / 60, target: self, selector: #selector(revealFrame),
                    userInfo: nil, repeats: true)
            }
        } else {
            stopReveal()
        }
        jump.frame = NSRect(
            x: (bounds.width - 32) / 2,
            y: isFlipped ? bounds.height - max(8, composerInset - 16) - 32 : max(8, composerInset - 16),
            width: 32, height: 32)
        updateJump()
    }

    @objc private func revealFrame() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
    private func stopReveal() {
        revealTimer?.invalidate()
        revealTimer = nil
        revealStart = nil
        revealFrom.removeAll()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { fieldHandle?.thread = self }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            if fieldHandle?.thread === self { fieldHandle?.thread = nil }
            stopReveal()
            removeFieldAction()
            field = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private var endY: CGFloat {
        let clip = contentView
        return clip.constrainBoundsRect(
            NSRect(
                x: 0, y: document.bounds.height + composerInset + clip.bounds.height,
                width: clip.bounds.width, height: clip.bounds.height)
        ).minY
    }
    var endDistance: CGFloat { max(0, endY - contentView.bounds.minY) }
    var showsJump: Bool { !jump.isHidden }
    func rowView(_ id: AskThreadRow.ID) -> NSView? { hosts[id] }
    private func scrollTo(_ y: CGFloat) {
        let clip = contentView
        var rect = clip.bounds
        rect.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(rect).origin)
        reflectScrolledClipView(clip)
    }

    @objc private func recordOwnerPosition() {
        anchoredEnd = nil
        pinned = endDistance <= 24
        updateJump()
    }
    @objc private func boundsDidChange() { updateJump() }
    private func updateJump() { jump.isHidden = pinned || endDistance <= 48 }

    public override func keyDown(with event: NSEvent) {
        if handleScrollKey(event) { return }
        super.keyDown(with: event)
    }
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 125,
            event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
                == .command
        {
            jumpToLatest()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    private func handleScrollKey(_ event: NSEvent) -> Bool {
        let delta: CGFloat
        switch event.keyCode {
        case 126: delta = -verticalLineScroll
        case 125: delta = verticalLineScroll
        case 116: delta = -contentView.bounds.height
        case 121: delta = contentView.bounds.height
        case 115: delta = -endY
        case 119: delta = endY
        default: return false
        }
        scrollTo(contentView.bounds.minY + delta)
        recordOwnerPosition()
        return true
    }
    @objc public func jumpToLatest() {
        pinned = true
        anchoredEnd = nil
        scrollTo(endY)
        updateJump()
    }

    func copyAnswerAction(firstResponder: NSResponder?) -> (() -> Void)? {
        let replies = rows.reversed().filter { $0.id.side == .reply }
        if let focused = firstResponder as? NSView,
            let row = replies.first(where: { row in hosts[row.id].map { focused.isDescendant(of: $0) } == true }),
            let host = hosts[row.id]
        {
            return copyAction(in: host)
        }

        var visible = contentView.bounds
        visible.size.height = max(0, visible.height - composerInset)
        for row in replies {
            guard let host = hosts[row.id], visible.intersects(host.convert(host.bounds, to: contentView)),
                let action = copyAction(in: host)
            else { continue }
            return action
        }
        return nil
    }

    private func copyAction(in view: NSView) -> (() -> Void)? {
        if let group = view as? AskRowActionGroup { return group.copyAnswer }
        for child in view.subviews {
            if let action = copyAction(in: child) { return action }
        }
        return nil
    }

    private func syncField() {
        guard field !== fieldHandle?.textView else { return }
        removeFieldAction()
        field = fieldHandle?.textView
        updateFieldAction()
    }

    private func removeFieldAction() {
        guard let action = readLatestAction else { return }
        readLatestAction = nil
        if let field {
            field.setAccessibilityCustomActions((field.accessibilityCustomActions() ?? []).filter { $0 !== action })
        }
    }
    private func updateFieldAction() {
        guard let field else { return }
        guard rows.contains(where: { $0.id.side == .reply }) else {
            removeFieldAction()
            return
        }
        guard readLatestAction == nil else { return }
        let action = NSAccessibilityCustomAction(name: "Read Latest Answer") { [weak self] in
            guard let self, let latest = rows.last(where: { $0.id.side == .reply }), let view = hosts[latest.id] else {
                return false
            }
            scrollTo(view.frame.minY)
            anchoredEnd = endY
            view.setAccessibilityFocused(true)
            NSAccessibility.post(element: view, notification: .focusedUIElementChanged)
            return true
        }
        readLatestAction = action
        field.setAccessibilityCustomActions((field.accessibilityCustomActions() ?? []) + [action])
    }

    public override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        super.accessibilityCustomRotors()
            + ["Turns", "Citations"].map { NSAccessibilityCustomRotor(label: $0, itemSearchDelegate: self) }
    }
    public func rotor(
        _ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    )
        -> NSAccessibilityCustomRotor.ItemResult?
    {
        let allTargets: [NSView] = rows.flatMap { row in
            guard let host = hosts[row.id] else { return [NSView]() }
            return rotor.label == "Turns" ? [host] : citationButtons(in: host)
        }
        let filter = searchParameters.filterString
        let targets = allTargets.filter {
            filter.isEmpty || ($0.accessibilityLabel() ?? "").localizedCaseInsensitiveContains(filter)
        }
        let previous = searchParameters.currentItem?.targetElement
        let index = targets.firstIndex { $0 === previous }
        let next = searchParameters.searchDirection == .next ? (index ?? -1) + 1 : (index ?? targets.count) - 1
        guard targets.indices.contains(next) else { return nil }
        let target = targets[next]
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: target)
        result.customLabel = target.accessibilityLabel()
        return result
    }

    private func citationButtons(in view: NSView) -> [NSView] {
        if let button = view as? AskSourceButton { return button.previewsOnHover ? [button] : [] }
        return view.subviews.flatMap { citationButtons(in: $0) }
    }
}
