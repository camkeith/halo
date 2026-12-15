import AppKit

/// The note toolbar's Dictate item (design D18): the thick hourglass as a template glyph at
/// rest; while its dictation listens, the glyph fills from the bottom with the capture's
/// smoothed loudness in the floating bar's matte two-stop (gold means listening). State is
/// shown by motion, not words; VoiceOver hears the label and the listening state. Under
/// Reduce Motion the fill is the floating bar's listening still.
public final class DictateItemView: NSView {
    public enum State: Sendable, Equatable {
        /// Ready to start a dictation into this note.
        case idle
        /// This note's dictation is listening.
        case listening
        /// The hotkey or microphone is not ready (`HealthReport`): disabled, never dead.
        case unavailable
    }

    public static let label = "Dictate"
    public static let readyHelp = "Dictate into this note"
    public static let unavailableHelp = "Dictation isn't ready"
    public static let listeningValue = "Listening"
    public static let idleValue = "Not listening"
    public static let side: CGFloat = 20

    public var state: State = .idle {
        didSet { if state != oldValue { update() } }
    }
    /// Reduce Motion stills the fill; the App passes the system setting and its changes.
    public var reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        didSet { if reduceMotion != oldValue { update() } }
    }
    /// The capture's smoothed level in dBFS, as the floating bar reads it, sampled by the
    /// display link while listening.
    public var level: (@MainActor () -> Double)? {
        didSet { live.level = level }
    }
    /// Starts or ends this note's locked dictation.
    public var onPress: (@MainActor () -> Void)?

    private let glyph = NSImageView()
    private let still = NSImageView()
    private let live = HourglassMarkView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [glyph, still] {
            view.imageScaling = .scaleProportionallyUpOrDown
            view.setAccessibilityElement(false)
        }
        let mark = HaloBrand.smallMark(dark: false)?.copy() as? NSImage
        mark?.isTemplate = true
        glyph.image = mark
        glyph.contentTintColor = HaloTokens.Color.ink2.nsColor
        live.setAccessibilityElement(false)
        for view in [glyph, still, live] as [NSView] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        update()
    }

    public convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
    }

    required init?(coder: NSCoder) { nil }

    public override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }

    /// True while the live fill (not the template glyph or the still) is showing.
    public var isShowingLiveFill: Bool { !live.isHidden }
    /// True while the Reduce Motion listening still is showing.
    public var isShowingStill: Bool { !still.isHidden }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStill()
    }

    private func update() {
        let listening = state == .listening
        glyph.isHidden = listening
        glyph.alphaValue = state == .unavailable ? 0.4 : 1
        live.isHidden = !listening || reduceMotion
        still.isHidden = !listening || !reduceMotion
        updateStill()
        live.apply(FloatingBarModel(kind: listening && !reduceMotion ? .listening(labeled: false) : .hidden))
        toolTip = help
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func updateStill() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        still.image = FloatingBarGlyph.image(for: .listening(labeled: false), dark: dark)
    }

    private var help: String { state == .unavailable ? Self.unavailableHelp : Self.readyHelp }

    // MARK: Pressing

    public override func mouseDown(with event: NSEvent) {
        press()
    }

    @discardableResult
    func press() -> Bool {
        guard state != .unavailable else { return false }
        onPress?()
        return true
    }

    // MARK: Accessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityLabel() -> String? { Self.label }
    public override func accessibilityValue() -> Any? { state == .listening ? Self.listeningValue : Self.idleValue }
    public override func accessibilityHelp() -> String? { help }
    public override func isAccessibilityEnabled() -> Bool { state != .unavailable }
    public override func accessibilityPerformPress() -> Bool { press() }
}
