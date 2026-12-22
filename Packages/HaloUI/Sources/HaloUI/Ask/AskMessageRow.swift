import SwiftUI

/// The host supplies the selected version's values. During editing these are its draft values.
public struct AskMessageInput {
    public var text: String
    public var cards: [AskCardInput]
    public var lookIn: AskComposerState.LookIn
    public var time: String
    public var sentTooltip: String
    public var ordinal: Int
    public var count: Int
    public var queued: Bool
    public var queueFailure: String?
    public var canRetryQueue: Bool
    public var canRestoreQueue: Bool

    public init(
        text: String, cards: [AskCardInput], lookIn: AskComposerState.LookIn, time: String,
        sentTooltip: String, ordinal: Int = 1, count: Int = 1, queued: Bool = false,
        queueFailure: String? = nil, canRetryQueue: Bool = false, canRestoreQueue: Bool = false
    ) {
        self.text = text
        self.cards = cards
        self.lookIn = lookIn
        self.time = time
        self.sentTooltip = sentTooltip
        self.ordinal = ordinal
        self.count = count
        self.queued = queued
        self.queueFailure = queueFailure
        self.canRetryQueue = canRetryQueue
        self.canRestoreQueue = canRestoreQueue
    }

    var spokenLabel: String { "You, \(text)" }
}

public enum AskMessageAction: String {
    case edit = "Edit"
    case addFiles = "Add Files…"
    case cancel = "Cancel"
    case send = "Send"
    case previous = "Previous version"
    case next = "Next version"
    case sendNow = "Send Now"
    case retrySend = "Retry Send"
    case restoreDraft = "Restore Draft"
    case remove = "Remove"
    case remember = "Remember…"
}

struct AskVersions: View {
    var ordinal: Int
    var count: Int
    var appearance: AskAppearance
    var step: (Int) -> Void
    var body: some View {
        if count > 1 {
            HStack(spacing: 4) {
                arrow(-1)
                Text("\(ordinal)/\(count)").monospacedDigit()
                arrow(1)
            }
        }
    }

    private func arrow(_ delta: Int) -> some View {
        let title = delta < 0 ? "Previous version" : "Next version"
        return Button(title, systemImage: delta < 0 ? "chevron.left" : "chevron.right") { step(delta) }
            .labelStyle(.iconOnly).askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus().help(
                title
            ).accessibilityValue("Version \(ordinal) of \(count)")
            .disabled(!(1...count).contains(ordinal + delta))
    }
}

/// A text action that participates directly in the window's AppKit key loop.
struct AskInlineButton: NSViewRepresentable {
    let title: String
    /// The label alone, like `AskPlainButtonStyle`, instead of the small filled capsule.
    var plain = false
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = AskWashButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
        if plain {
            button.isBordered = false
            button.font = .systemFont(ofSize: NSFont.systemFontSize)
        } else {
            button.bezelStyle = .inline
            button.controlSize = .small
            button.washRadius = nil
        }
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        // `ink`: the system draws an inline bezel's title, and a borderless one, in its secondary color, which reads as
        // disabled (3.68:1 in light).
        let ink = NSMutableAttributedString(attributedString: button.attributedTitle)
        ink.addAttribute(
            .foregroundColor, value: HaloTokens.Color.ink.nsColor, range: NSRange(location: 0, length: ink.length))
        button.attributedTitle = ink
        context.coordinator.action = action
    }

    /// The title's own width, so a row of these never stretches them.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        return plain ? CGSize(width: size.width + 2 * HaloTokens.Spacing.sm, height: max(size.height, 24)) : size
    }

    final class Coordinator: NSObject {
        var action: (() -> Void)?
        @objc func press() { action?() }
    }
}

/// Places the bubble at its final trailing edge using the width proposed in the very first layout pass.
struct AskBubbleLayout: Layout {
    static func width(_ available: CGFloat) -> CGFloat { min(available * 0.85, HaloTokens.Layout.bubbleMaxWidth) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? HaloTokens.Layout.bubbleMaxWidth
        return CGSize(
            width: width, height: subviews.first?.sizeThatFits(.init(width: Self.width(width), height: nil)).height ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing,
            proposal: .init(width: Self.width(bounds.width), height: nil))
    }
}

#if DEBUG
    // A non-interactive geometry marker for the hosted display-cycle regression.
    private struct AskBubbleGeometryMarker: NSViewRepresentable {
        private final class Marker: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> NSView {
            let view = Marker()
            view.identifier = NSUserInterfaceItemIdentifier("AskBubbleGeometry")
            view.setAccessibilityElement(false)
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {}
    }
#endif

public struct AskMessageRow: View {
    let message: AskMessageInput
    /// A binding is present only while editing this version. Card and Look in changes also belong to that draft.
    let editing: Binding<String>?
    let canSend: Bool
    let canAddFiles: Bool
    let canEdit: Bool
    let canRemember: Bool
    let appearance: AskAppearance
    let cards: AskCardActions
    let toggleLookIn: (String) -> LookInMenuInput?
    let copyText: (() -> Bool)?
    let perform: (AskMessageAction) -> Void
    @State private var hover = false
    @State private var focus = false
    /// The row's own keyboard focus, drawn as a ring that follows the bubble's radius (the system ring is a rectangle).
    @State private var keyboardFocus = false
    @State private var anchor = AskMenuAnchor()
    @State private var copyFeedback = AskCopyFeedback()

    public init(
        message: AskMessageInput, editing: Binding<String>? = nil, canSend: Bool,
        canAddFiles: Bool = true, canEdit: Bool = true, canRemember: Bool = false, appearance: AskAppearance,
        cards: AskCardActions,
        toggleLookIn: @escaping (String) -> LookInMenuInput?, copy: (() -> Bool)? = nil,
        perform: @escaping (AskMessageAction) -> Void
    ) {
        self.message = message
        self.editing = editing
        self.canSend = canSend
        self.canAddFiles = canAddFiles
        self.canEdit = canEdit
        self.canRemember = canRemember
        self.appearance = appearance
        self.cards = cards
        self.toggleLookIn = toggleLookIn
        self.copyText = message.text.isEmpty ? nil : copy
        self.perform = perform
    }

    var edgeWidth: CGFloat { appearance.increaseContrast ? 1 : 0 }

    /// Keyboard focus is one fill step deeper, never a ring (D41).
    static func bubbleFill(focused: Bool) -> ColorToken {
        focused ? HaloTokens.Color.sidebarSelection : HaloTokens.Color.sunken
    }

    public var body: some View {
        AskBubbleLayout {
            VStack(alignment: .trailing, spacing: 4) {
                if !message.cards.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(message.cards) { card in
                                AskPreviewCard(
                                    card: card, removable: editing != nil, appearance: appearance, actions: cards
                                ).askRowFocus()
                            }
                        }.padding(4)
                    }.scrollIndicators(.hidden).defaultScrollAnchor(.trailing, for: .alignment)
                }
                Group {
                    if let editing {
                        VStack(alignment: .leading) {
                            TextField("Edit your message", text: editing, axis: .vertical)
                                .textFieldStyle(.plain)
                                .accessibilityHint("Return sends a new version. Escape cancels.")
                                .onSubmit { if canSend { perform(.send) } }
                                .onExitCommand { perform(.cancel) }
                            HStack {
                                if canAddFiles {
                                    AskInlineButton(title: "Add Files…", plain: true) { perform(.addFiles) }
                                }
                                Button(message.lookIn.label) {
                                    if let view = anchor.view {
                                        LookInMenu(input: message.lookIn.menu, onToggle: toggleLookIn).popUp(
                                            below: view)
                                    }
                                }.askControlStyle(plain).background(AskMenuAnchorView(anchor: anchor))
                                    .accessibilityValue(
                                        message.lookIn.fullLabel)
                                Spacer()
                                Button("Cancel") { perform(.cancel) }.askControlStyle(plain)
                                Button("Send") { perform(.send) }.askControlStyle(plain).disabled(!canSend)
                            }
                            // The labels, not their hover fills, align with the text above.
                            .padding(.horizontal, -HaloTokens.Spacing.sm)
                        }
                    } else {
                        Text(message.text).haloTextStyle(HaloTokens.Typography.readingHuman).textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(
                    Self.bubbleFill(focused: keyboardFocus && editing == nil).color,
                    in: RoundedRectangle(cornerRadius: HaloTokens.Radius.bubble)
                )
                .overlay {
                    #if DEBUG
                        AskBubbleGeometryMarker().allowsHitTesting(false).accessibilityHidden(true)
                    #endif
                    if edgeWidth > 0 {
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.bubble).strokeBorder(
                            AskAppearance.borderHC.color,
                            lineWidth: keyboardFocus && editing == nil ? 2 * edgeWidth : edgeWidth)
                    }
                }
                if message.queued {
                    VStack(alignment: .trailing, spacing: HaloTokens.Spacing.xs) {
                        if let failure = message.queueFailure {
                            Text(failure).haloTextStyle(HaloTokens.Typography.monoMeta)
                        }
                        HStack {
                            if message.queueFailure == nil {
                                Text("Sends after this reply")
                                AskInlineButton(title: "Send Now") { perform(.sendNow) }
                            } else {
                                if message.canRetryQueue {
                                    AskInlineButton(title: "Retry Send") { perform(.retrySend) }
                                }
                                if message.canRestoreQueue {
                                    AskInlineButton(title: "Restore Draft") { perform(.restoreDraft) }
                                }
                            }
                            AskInlineButton(title: "Remove") { perform(.remove) }
                        }
                    }
                } else if editing == nil {
                    HStack {
                        AskRowActionStrip(
                            items: actionItems,
                            revealed: hover || focus || copyFeedback.deadline != nil, appearance: appearance
                        ) { name in
                            if name == "Copy" {
                                copy()
                            } else if let action = AskMessageAction(rawValue: name) {
                                perform(action)
                            }
                        }
                        AskVersions(ordinal: message.ordinal, count: message.count, appearance: appearance) {
                            perform($0 < 0 ? .previous : .next)
                        }
                        Text(message.time).foregroundStyle(HaloTokens.Color.ink3.color).help(message.sentTooltip)
                    }.haloTextStyle(HaloTokens.Typography.monoMeta).frame(minHeight: 24)
                }
            }
            .buttonStyle(.plain)
            .focusable().focusEffectDisabled().askRowFocus { keyboardFocus = $0 }
            .onPreferenceChange(AskRowFocusKey.self) { focus = $0 }.onHover { hover = $0 }
            .animation(
                appearance.animation(hover || focus ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut),
                value: hover || focus
            )
            .accessibilityElement(children: .contain).accessibilityLabel(message.spokenLabel).accessibilityValue(
                message.sentTooltip
            )
            .accessibilityActions { rowActions }
            .contextMenu { rowActions }
        }.transition(.opacity).askCopyFeedback($copyFeedback)
    }

    private var plain: AskPlainButtonStyle { AskPlainButtonStyle(appearance: appearance) }

    private var actionItems: [AskRowActionStrip.Item] {
        var items: [AskRowActionStrip.Item] = []
        if copyText != nil {
            items.append(.init(name: "Copy", symbol: copyFeedback.deadline == nil ? "doc.on.doc" : "checkmark"))
        }
        if canEdit { items.append(.init(name: "Edit", symbol: "pencil")) }
        // Selectable text shows the system's own menu, so the context menu alone would hide this over the words.
        if canRemember { items.append(.init(name: AskMessageAction.remember.rawValue, symbol: "bookmark")) }
        return items
    }

    @ViewBuilder private var rowActions: some View {
        if editing == nil && !message.queued {
            if copyText != nil { Button("Copy") { copy() } }
            if canEdit { Button("Edit") { perform(.edit) } }
            if canRemember { Button(AskMessageAction.remember.rawValue) { perform(.remember) } }
            if message.ordinal > 1 { Button("Previous version") { perform(.previous) } }
            if message.ordinal < message.count { Button("Next version") { perform(.next) } }
        }
    }

    private func copy() {
        guard copyText?() == true else { return }
        copyFeedback.confirm()
    }
}

struct AskCopyFeedback {
    private(set) var deadline: ContinuousClock.Instant?

    mutating func confirm(at now: ContinuousClock.Instant = .now) {
        deadline = now + .seconds(2)
    }

    mutating func expire(_ expected: ContinuousClock.Instant) {
        if deadline == expected { deadline = nil }
    }
}

extension View {
    func askCopyFeedback(_ feedback: Binding<AskCopyFeedback>) -> some View {
        let current = feedback.wrappedValue.deadline
        return task(id: current) {
            guard let current else { return }
            do { try await Task.sleep(until: current, clock: .continuous) } catch { return }
            feedback.wrappedValue.expire(current)
        }
    }
}

public struct AskJumpToLatest: View {
    let jump: () -> Void
    public init(jump: @escaping () -> Void) { self.jump = jump }
    public var body: some View {
        Button("Jump to latest", systemImage: "arrow.down", action: jump)
            .labelStyle(.iconOnly).frame(width: 32, height: 32).clipShape(Circle()).help("Jump to latest (⌘↓)")
            .keyboardShortcut(.downArrow, modifiers: .command)
    }
}

/// Each independently focusable SwiftUI child contributes to the enclosing row's reveal.
struct AskRowFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

private struct AskRowFocus: ViewModifier {
    let fills: Bool
    let keyboardChanged: ((Bool) -> Void)?
    @FocusState private var keyboard: Bool
    @AccessibilityFocusState private var accessibility: Bool
    func body(content: Content) -> some View {
        content.focused($keyboard).accessibilityFocused($accessibility)
            .background {
                if fills && keyboard {
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.lg)
                        .fill(HaloTokens.Color.sidebarSelection.color.opacity(AskWash.hover))
                        .padding(-HaloTokens.Spacing.xs)
                }
            }
            .transformPreference(AskRowFocusKey.self) { $0 = $0 || keyboard || accessibility }
            .onChange(of: keyboard) { _, now in keyboardChanged?(now) }
    }
}

extension View {
    /// `keyboardChanged` hears only this view's own keyboard focus, not its focusable children's.
    /// `fills` draws the soft focus fill for a system control that has no style of its own.
    func askRowFocus(fills: Bool = false, keyboardChanged: ((Bool) -> Void)? = nil) -> some View {
        modifier(AskRowFocus(fills: fills, keyboardChanged: keyboardChanged))
    }
}

/// Keeping the native buttons in their frames also keeps the hidden actions in the keyboard loop.
struct AskRowActionStrip: NSViewRepresentable {
    struct Item: Equatable {
        let name: String
        let symbol: String?
    }
    let items: [Item]
    let revealed: Bool
    let appearance: AskAppearance
    var copyAnswer: (() -> Void)?
    let invoke: (String) -> Void

    func makeNSView(context: Context) -> AskRowActionGroup { AskRowActionGroup() }
    func updateNSView(_ group: AskRowActionGroup, context: Context) {
        group.copyAnswer = copyAnswer
        group.update(items: items, revealed: revealed, appearance: appearance, invoke: invoke)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AskRowActionGroup, context: Context) -> CGSize? {
        CGSize(width: items.filter { $0.symbol != nil }.count * 32, height: 32)
    }
}

@MainActor final class AskRowActionGroup: NSView {
    var copyAnswer: (() -> Void)?
    private var items: [AskRowActionStrip.Item] = []
    private var buttons: [ActionButton] = []
    private var revealed = false
    private var displaySettings = AskAppearance()
    private var invoke: ((String) -> Void)?
    private(set) var iconsVisible = false

    func update(
        items: [AskRowActionStrip.Item], revealed: Bool, appearance: AskAppearance,
        invoke: @escaping (String) -> Void
    ) {
        self.invoke = invoke
        self.displaySettings = appearance
        self.revealed = revealed
        if self.items.map(\.name) != items.map(\.name) {
            for button in buttons { button.removeFromSuperview() }
            self.items = items
            buttons = items.filter { $0.symbol != nil }.map { item in
                let button = ActionButton()
                button.title = ""
                button.identifier = .init(item.name)
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.setAccessibilityLabel(item.name)
                button.toolTip = item.name
                button.target = self
                button.action = #selector(press(_:))
                addSubview(button)
                return button
            }
            let menu = NSMenu()
            for item in items {
                let entry = menu.addItem(withTitle: item.name, action: #selector(choose(_:)), keyEquivalent: "")
                entry.target = self
            }
            self.menu = menu
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel("Message actions")
            setAccessibilityCustomActions(
                items.map { item in
                    NSAccessibilityCustomAction(name: item.name) { [weak self] in
                        self?.invoke?(item.name)
                        return self != nil
                    }
                })
        }
        for (button, item) in zip(buttons, items.filter({ $0.symbol != nil })) {
            guard let symbol = item.symbol else { continue }
            button.glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        }
        updateVisibility()
        needsLayout = true
    }

    fileprivate func updateVisibility() {
        let visible = revealed || buttons.contains { $0.keyboardFocused || $0.voiceOverFocused }
        iconsVisible = visible
        for button in buttons {
            // Fade the glyph alone. Buttons retain hit areas, accessibility and keyboard eligibility.
            let opacity: CGFloat = visible ? 1 : 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration =
                    displaySettings.reduceMotion ? 0 : visible ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut
                button.glyph.animator().alphaValue = opacity
            }
        }
    }

    override func layout() {
        super.layout()
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(index * 32), y: 0, width: 32, height: 32)
        }
    }

    @objc private func press(_ button: NSButton) {
        if let name = button.identifier?.rawValue { invoke?(name) }
    }
    @objc private func choose(_ item: NSMenuItem) { invoke?(item.title) }

    final class ActionButton: AskWashButton {
        class Glyph: NSImageView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
        let glyph = Glyph()
        override init(frame: NSRect) {
            super.init(frame: frame)
            glyph.contentTintColor = HaloTokens.Color.ink2.nsColor
            glyph.setAccessibilityElement(false)
            addSubview(glyph)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            glyph.frame = bounds.insetBy(dx: 8, dy: 8)
        }
        fileprivate var keyboardFocused = false
        fileprivate var voiceOverFocused = false
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            keyboardFocused = accepted
            (superview as? AskRowActionGroup)?.updateVisibility()
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned {
                keyboardFocused = false
                (superview as? AskRowActionGroup)?.updateVisibility()
            }
            return resigned
        }
        override func setAccessibilityFocused(_ value: Bool) {
            super.setAccessibilityFocused(value)
            voiceOverFocused = value
            (superview as? AskRowActionGroup)?.updateVisibility()
        }
    }
}
