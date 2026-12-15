import AppKit

/// Plays the light tick of a notch crossing; tests inject a counter (owner rule PLAYBACK SPEED CONTROL).
@MainActor public protocol HapticPerformer: AnyObject {
    func performNotch()
}

/// The trackpad's alignment haptic: Force Touch trackpads feel it, other input devices do nothing.
@MainActor public final class SystemHapticPerformer: HapticPerformer {
    public init() {}

    public func performNotch() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

/// The speed chip (add-transcript-player D11): the exact speed as a bare Martian Mono label with no stroke, a soft
/// rounded `sunken` hover fill that fades in, the pointing-hand cursor, a tooltip, Option-click for 1×, and an
/// adjustable VoiceOver element "Playback speed" that steps by notch. A click opens the notched slider popover.
@MainActor public final class SpeedChip: NSView {
    var notch = PlayerSpeeds.normalNotch
    var labels = PlayerSpeeds.labels
    var values = PlayerSpeeds.values
    var setNotch: (Int) -> Void = { _ in }
    var haptics: any HapticPerformer = SystemHapticPerformer()
    private let field = NSTextField(labelWithString: "1\u{00D7}")
    private let fill = CALayer()
    private var hovered = false
    private var pressed = false
    private var trackingArea: NSTrackingArea?
    private(set) var popover: NSPopover?
    private(set) var slider: NotchedSpeedSlider?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    /// Tab reaches it only with keyboard navigation on, like a system button, so a window never opens with its ring.
    public override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && super.canBecomeKeyView }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.cornerRadius = HaloTokens.Radius.md
        fill.opacity = 0
        layer?.addSublayer(fill)
        field.font = PlayerFonts.monoFont
        field.alignment = .center
        addSubview(field)
        toolTip = "Playback speed ([ and ]). Option-click for 1\u{00D7}."
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback speed")
    }

    required init?(coder: NSCoder) { nil }

    public override var intrinsicContentSize: NSSize { NSSize(width: 52, height: 24) }

    func update(notch: Int, labels: [String], values: [String]) {
        self.notch = notch
        self.labels = labels
        self.values = values
        field.stringValue = labels.indices.contains(notch) ? labels[notch] : ""
        setAccessibilityValue(values.indices.contains(notch) ? values[notch] : "")
        slider?.setNotch(notch, animated: true)
        slider?.labels = labels
        needsLayout = true
    }

    /// The fill under the label at rest, on hover and pressed: no stroke at rest (CLEAN rule).
    var restingStroke: CGFloat { layer?.borderWidth ?? 0 }

    public override func layout() {
        super.layout()
        fill.frame = bounds
        field.sizeToFit()
        field.frame = CGRect(
            x: 0, y: (bounds.height - field.frame.height) / 2, width: bounds.width, height: field.frame.height)
        applyColors()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fill.backgroundColor = (pressed ? HaloTokens.Color.controlPressed : HaloTokens.Color.sunken).nsColor.cgColor
            field.textColor = HaloTokens.Color.ink2.nsColor
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
            owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    public override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    public override func mouseEntered(with event: NSEvent) { setHovered(true) }
    public override func mouseExited(with event: NSEvent) { setHovered(false) }

    func setHovered(_ value: Bool) {
        hovered = value
        let target: Float = value || pressed ? 1 : 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fill.presentation()?.opacity ?? fill.opacity
        fade.toValue = target
        fade.duration = PlayerMotion.reduceMotion ? 0 : (value ? 0.12 : 0.16)
        fill.opacity = target
        if !PlayerMotion.reduceMotion { fill.add(fade, forKey: "hover") }
    }

    public override func mouseDown(with event: NSEvent) {
        pressed = true
        applyColors()
        fill.opacity = 1
    }

    public override func mouseUp(with event: NSEvent) {
        pressed = false
        applyColors()
        setHovered(hovered)
        if event.modifierFlags.contains(.option) {
            setNotch(PlayerSpeeds.normalNotch)
            return
        }
        openPopover()
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49, 36: openPopover()
        default: super.keyDown(with: event)
        }
    }

    public override func accessibilityPerformIncrement() -> Bool {
        setNotch(min(notch + 1, PlayerSpeeds.labels.count - 1))
        return true
    }

    public override func accessibilityPerformDecrement() -> Bool {
        setNotch(max(notch - 1, 0))
        return true
    }

    public override func accessibilityPerformPress() -> Bool {
        openPopover()
        return true
    }

    /// Opens the notched slider under the chip, arrow anchored on it; the system flips it at screen edges.
    public func openPopover() {
        if let popover, popover.isShown { return }
        let slider = NotchedSpeedSlider(frame: NSRect(x: 0, y: 0, width: 280, height: 64))
        slider.labels = labels
        slider.haptics = haptics
        slider.setNotch(notch, animated: false)
        slider.onChange = { [weak self] notch in self?.setNotch(notch) }
        slider.onClose = { [weak self] in
            self?.closePopover()
            self?.window?.makeFirstResponder(self)
        }
        let controller = NSViewController()
        controller.view = slider
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !PlayerMotion.reduceMotion
        popover.contentViewController = controller
        popover.contentSize = slider.frame.size
        self.popover = popover
        self.slider = slider
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        slider.window?.makeFirstResponder(slider)
    }

    /// Closes the popover if it is open. The window's focus stays where it is: only Esc and Return in the popover bring
    /// it back to the chip, because the row also closes it when its recording goes, while the user types elsewhere.
    public func closePopover() {
        popover?.close()
        popover = nil
        slider = nil
    }
}

/// The notched slider in the speed popover: 8 detents evenly spaced by index, labels under 0.5×, 1×, 2× and 3× only,
/// the exact value on the thumb. Dragging snaps to the nearest notch, applies the speed live, and plays one haptic
/// tick per notch crossed. ← → ↓ ↑ step, Home and End go to the ends, Esc and Return close.
@MainActor public final class NotchedSpeedSlider: NSView {
    static let inset: CGFloat = 24
    var labels = PlayerSpeeds.labels {
        didSet { needsDisplay = true }
    }
    var onChange: (Int) -> Void = { _ in }
    var onClose: () -> Void = {}
    var haptics: any HapticPerformer = SystemHapticPerformer()
    private(set) var notch = PlayerSpeeds.normalNotch
    private let thumb = CALayer()
    private let thumbText = CATextLayer()
    private var dragging = false

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        thumb.cornerRadius = 10
        thumb.shadowOpacity = 0.2
        thumb.shadowRadius = 3
        thumb.shadowOffset = CGSize(width: 0, height: -1)
        thumbText.fontSize = 11
        thumbText.font = PlayerFonts.mono
        thumbText.alignmentMode = .center
        thumbText.contentsScale = 2
        thumb.addSublayer(thumbText)
        layer?.addSublayer(thumb)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback speed")
    }

    required init?(coder: NSCoder) { nil }

    var trackY: CGFloat { 24 }

    /// The x of notch `index`, evenly spaced by index (not by value).
    func x(ofNotch index: Int) -> CGFloat {
        let usable = bounds.width - 2 * Self.inset
        return Self.inset + usable * CGFloat(index) / CGFloat(PlayerSpeeds.labels.count - 1)
    }

    /// The nearest notch to `x`.
    func nearestNotch(toX x: CGFloat) -> Int {
        let usable = max(bounds.width - 2 * Self.inset, 1)
        let raw = (x - Self.inset) / usable * CGFloat(PlayerSpeeds.labels.count - 1)
        return min(max(Int(raw.rounded()), 0), PlayerSpeeds.labels.count - 1)
    }

    func setNotch(_ value: Int, animated: Bool) {
        notch = min(max(value, 0), PlayerSpeeds.labels.count - 1)
        let label = labels.indices.contains(notch) ? labels[notch] : ""
        setAccessibilityValue(PlayerSpeeds.values[notch])
        CATransaction.begin()
        // The thumb settles on a notch over 80 ms; under Reduce Motion it jumps.
        let glide = animated && !PlayerMotion.reduceMotion
        CATransaction.setDisableActions(!glide)
        CATransaction.setAnimationDuration(0.08)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        let width: CGFloat = 52
        thumb.frame = CGRect(x: x(ofNotch: notch) - width / 2, y: trackY - 10, width: width, height: 20)
        thumbText.frame = CGRect(x: 0, y: 3, width: width, height: 16)
        thumbText.string = label
        CATransaction.commit()
    }

    /// Moves to `value` from a user gesture: one haptic tick per notch crossed and the speed applied live.
    func step(to value: Int) {
        let target = min(max(value, 0), PlayerSpeeds.labels.count - 1)
        guard target != notch else { return }
        let direction = target > notch ? 1 : -1
        var current = notch
        while current != target {
            current += direction
            haptics.performNotch()
            onChange(current)
        }
        setNotch(target, animated: true)
    }

    public override func layout() {
        super.layout()
        setNotch(notch, animated: false)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let contrast = PlayerMotion.increaseContrast
        let lines = (contrast ? HaloTokens.Color.ink2 : HaloTokens.Color.border).nsColor
        lines.setFill()
        NSRect(x: Self.inset, y: trackY - 1, width: bounds.width - 2 * Self.inset, height: 2).fill()
        for index in PlayerSpeeds.labels.indices {
            NSRect(x: x(ofNotch: index) - 0.5, y: trackY + 3, width: 1, height: 4).fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: PlayerFonts.monoFont, .foregroundColor: HaloTokens.Color.ink3.nsColor,
        ]
        for index in PlayerSpeeds.labelledNotches where labels.indices.contains(index) {
            let text = NSAttributedString(string: labels[index], attributes: attributes)
            let size = text.size()
            text.draw(at: NSPoint(x: x(ofNotch: index) - size.width / 2, y: trackY + 12))
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            thumb.backgroundColor = HaloTokens.Color.surface.nsColor.cgColor
            thumb.borderWidth = contrast ? 1 : 0
            thumb.borderColor = HaloTokens.Color.ink.nsColor.cgColor
            thumbText.foregroundColor = HaloTokens.Color.ink.nsColor.cgColor
        }
    }

    public override func mouseDown(with event: NSEvent) {
        dragging = true
        step(to: nearestNotch(toX: convert(event.locationInWindow, from: nil).x))
    }

    public override func mouseDragged(with event: NSEvent) {
        step(to: nearestNotch(toX: convert(event.locationInWindow, from: nil).x))
    }

    public override func mouseUp(with event: NSEvent) {
        dragging = false
        step(to: nearestNotch(toX: convert(event.locationInWindow, from: nil).x))
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: step(to: notch - 1)
        case 124, 126: step(to: notch + 1)
        case 115: step(to: 0)
        case 119: step(to: PlayerSpeeds.labels.count - 1)
        case 53, 36, 76: onClose()
        default:
            switch event.charactersIgnoringModifiers {
            case "[": step(to: notch - 1)
            case "]": step(to: notch + 1)
            default: super.keyDown(with: event)
            }
        }
    }

    public override func cancelOperation(_ sender: Any?) { onClose() }

    public override func accessibilityPerformIncrement() -> Bool {
        step(to: notch + 1)
        return true
    }

    public override func accessibilityPerformDecrement() -> Bool {
        step(to: notch - 1)
        return true
    }
}
