import AppKit
import SwiftUI

/// Ask's one hover, press and keyboard-focus treatment (add-ask D41): nothing has an outline at rest. A soft neutral
/// fill fades in behind the glyph or label, steps deeper while pressed, and marks keyboard focus instead of a ring.
/// SwiftUI controls fill with `sidebar-selection` under the label. AppKit controls that lie over a drawn label wash
/// it with `ink`, which reads the same on every neutral fill. Increase Contrast adds the only edge.
enum AskWash {
    static let hover = 0.6
    static let pressed = 1.0
    static let overlayHover: Float = 0.06
    static let overlayFocus: Float = 0.08
    static let overlayPressed: Float = 0.12

    static func overlayOpacity(hovering: Bool, focused: Bool, pressed: Bool) -> Float {
        if pressed { return overlayPressed }
        if focused { return overlayFocus }
        return hovering ? overlayHover : 0
    }

    /// Over a card raised on a `surface` panel (`askCardOnPanel`) the control draws no wash: a wash lies over the
    /// label, and on `sunken` the `ink` wash takes ink-3 and gold-ink below 4.5:1. The card blends its own fill under
    /// the label toward `surface` by this step instead (`askCardBackground`), which only raises the text's contrast.
    static func cardStep(hovering: Bool, focused: Bool, pressed: Bool) -> Double {
        if pressed || focused { return 1 }
        return hovering ? hover : 0
    }
}

/// An AppKit button that draws the wash itself and no focus ring. Subclasses that draw nothing lie over a SwiftUI
/// label; a standard button keeps its bezel under the wash.
@MainActor class AskWashButton: NSButton {
    /// The wash's corner radius; nil is a full capsule.
    var washRadius: CGFloat? = HaloTokens.Radius.lg { didSet { needsLayout = true } }
    /// False where the SwiftUI label under the button already fills on hover.
    var washesHover = true { didSet { updateWash() } }
    /// True over a whole Ask card raised on a `surface` panel: no wash; `cardStepChanged` gets `AskWash.cardStep`.
    var washesTowardPanel = false { didSet { if washesTowardPanel != oldValue { updateWash() } } }
    /// Receives the card's fill step while `washesTowardPanel`, only when it changes.
    var cardStepChanged: ((Double) -> Void)?
    private var reportedStep = 0.0
    /// Receives keyboard focus of a control over a whole card, in any host, only when it changes, so the card draws
    /// Increase Contrast's 2 pt focused edge (`askCardBackground(focused:)`).
    var cardFocusChanged: ((Bool) -> Void)?
    private var reportedFocus = false

    private let wash = CALayer()
    private var washArea: NSTrackingArea?
    private var hovering = false
    private var tracking = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        focusRingType = .none
        wash.opacity = 0
        wash.cornerCurve = .continuous
        wash.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "borderWidth": NSNull()]
    }

    required init?(coder: NSCoder) { nil }

    /// What the wash shows now (tests read it).
    var washOpacity: Float { wash.opacity }

    private var isFocused: Bool { window != nil && window?.firstResponder === self }

    private func updateWash() {
        let state = (hovering: hovering && washesHover && isEnabled, focused: isFocused, pressed: tracking && isEnabled)
        let step =
            washesTowardPanel
            ? AskWash.cardStep(hovering: state.hovering, focused: state.focused, pressed: state.pressed) : 0
        if step != reportedStep {
            reportedStep = step
            cardStepChanged?(step)
        }
        if state.focused != reportedFocus {
            reportedFocus = state.focused
            cardFocusChanged?(state.focused)
        }
        let opacity =
            washesTowardPanel
            ? 0 : AskWash.overlayOpacity(hovering: state.hovering, focused: state.focused, pressed: state.pressed)
        let workspace = NSWorkspace.shared
        CATransaction.begin()
        CATransaction.setAnimationDuration(
            workspace.accessibilityDisplayShouldReduceMotion
                ? 0 : opacity >= wash.opacity ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            wash.backgroundColor = HaloTokens.Color.ink.nsColor.cgColor
        }
        wash.opacity = opacity
        CATransaction.commit()
        // Increase Contrast keeps a visible boundary on the focused control.
        let edged = isFocused && workspace.accessibilityDisplayShouldIncreaseContrast
        layer?.borderWidth = edged ? 2 : 0
        layer?.cornerRadius = edged ? wash.cornerRadius : 0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = HaloTokens.Color.graphite.nsColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        if wash.superlayer == nil { layer?.insertSublayer(wash, at: 0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        wash.cornerRadius = washRadius.map { min($0, bounds.height / 2) } ?? bounds.height / 2
        CATransaction.commit()
        updateWash()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateWash()
    }

    override var isEnabled: Bool { didSet { updateWash() } }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // The window names its first responder after this returns.
        if accepted { Task { [weak self] in self?.updateWash() } }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { Task { [weak self] in self?.updateWash() } }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        tracking = true
        updateWash()
        super.mouseDown(with: event)
        tracking = false
        updateWash()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let washArea { removeTrackingArea(washArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self,
            userInfo: nil)
        washArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateWash()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateWash()
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

/// A plain text or glyph button inside the thread: the label alone, with the composer controls' soft fill on hover,
/// press and keyboard focus.
struct AskPlainButtonStyle: ButtonStyle {
    var appearance: AskAppearance

    func makeBody(configuration: Configuration) -> some View {
        AskPlainButtonBody(configuration: configuration, appearance: appearance)
    }
}

private struct AskPlainButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let appearance: AskAppearance
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.askFocused) private var isFocused

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.lg)
        let opacity = configuration.isPressed ? AskWash.pressed : hovering || isFocused ? AskWash.hover : 0
        configuration.label
            .foregroundStyle((isEnabled ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color)
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .frame(minWidth: 24, minHeight: 24)
            .background(shape.fill(HaloTokens.Color.sidebarSelection.color.opacity(isEnabled ? opacity : 0)))
            .overlay {
                if isFocused && appearance.increaseContrast {
                    shape.strokeBorder(HaloTokens.Color.graphite.color, lineWidth: 2)
                }
            }
            .contentShape(shape)
            .pointerStyle(isEnabled ? .link : nil)
            .onHover { inside in
                withAnimation(
                    appearance.animation(inside ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut)
                ) { hovering = inside }
            }
    }
}

extension EnvironmentValues {
    /// True in the label of an Ask control that holds keyboard focus. `AskFocusFill` sets it from the button's own
    /// focus, because the system ring is off wherever the fill marks focus.
    @Entry var askFocused = false
}

private struct AskFocusFill: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).focusEffectDisabled().environment(\.askFocused, focused)
    }
}

extension View {
    /// A button style whose label fills on keyboard focus.
    func askControlStyle<Style: ButtonStyle>(_ style: Style) -> some View {
        buttonStyle(style).modifier(AskFocusFill())
    }
}
