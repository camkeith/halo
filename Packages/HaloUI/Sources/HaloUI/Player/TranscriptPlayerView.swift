import AppKit
import QuartzCore
import SwiftUI

/// The transcript player row (add-transcript-player D11): Play or Pause, the contour with the ruler under it (fills the
/// width), the position "0:04 / 0:12", then the speed chip. It draws `TranscriptPlayerState` and reads the smooth
/// position from its `TranscriptPlaybackSource` once per frame while playing and visible (a display link; under Reduce
/// Motion a 250 ms step instead). Nothing runs while paused or idle (D16).
@MainActor public final class TranscriptPlayerView: NSView {
    public static let height: CGFloat = WaveformView.contourHeight + WaveformView.rulerHeight

    public static let meetingHeight: CGFloat = 2 * WaveformView.meetingLaneHeight + WaveformView.rulerHeight

    public let waveform = WaveformView()
    public let speedChip = SpeedChip()
    let playButton = PlayerPlayButton()
    let positionField = NSTextField(labelWithString: "0:00 / 0:00")
    public private(set) var state: TranscriptPlayerState?
    public weak var source: (any TranscriptPlaybackSource)? {
        didSet { waveform.source = source }
    }
    public var actions = TranscriptPlayerActions()
    /// Called with each frame's position, so the reading text follows (D12).
    public var onFrame: (Double) -> Void = { _ in }
    private var displayLink: CADisplayLink?
    private var stepTimer: Timer?
    private var shownSecond = -1
    private let meLabel = NSTextField(labelWithString: "Me")
    private let othersLabel = NSTextField(labelWithString: "Others")

    public override var isFlipped: Bool { true }
    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: waveform.intrinsicContentSize.height)
    }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        positionField.font = PlayerFonts.monoFont
        positionField.textColor = HaloTokens.Color.ink2.nsColor
        positionField.alignment = .right
        positionField.setAccessibilityElement(false)
        for view in [playButton, waveform, positionField, speedChip] as [NSView] { addSubview(view) }
        for label in [meLabel, othersLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = HaloTokens.Color.ink2.nsColor
            label.isHidden = true
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        playButton.target = self
        playButton.action = #selector(togglePlay)
        waveform.seek = { [weak self] in self?.actions.seek($0) }
        waveform.scrubbing = { [weak self] in self?.actions.scrubbing($0) }
        waveform.engage = { [weak self] in self?.actions.engage() }
        waveform.togglePlay = { [weak self] in self?.togglePlay() }
        speedChip.setNotch = { [weak self] in self?.actions.setSpeedNotch($0) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Playback")
    }

    required init?(coder: NSCoder) { nil }

    /// Applies new state; reads the position from the source.
    public func update(state: TranscriptPlayerState) {
        let previous = self.state
        self.state = state
        playButton.isPlaying = state.isPlaying
        playButton.isEnabled = state.availability == .ready && state.duration > 0
        playButton.toolTip = state.playTooltip
        playButton.setAccessibilityLabel(state.isPlaying ? state.pauseLabel : state.playLabel)
        if state.armedFromWord { playButton.setAccessibilityHelp("Plays from the word you clicked.") }
        speedChip.update(notch: state.speedNotch, labels: state.speedLabels, values: state.speedValues)
        waveform.update(state: state)
        if previous?.meetingTracks != state.meetingTracks {
            meLabel.isHidden = !state.meetingTracks
            othersLabel.isHidden = !state.meetingTracks
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        if previous?.id != state.id { speedChip.closePopover() }
        if previous?.id != state.id || previous?.duration != state.duration { shownSecond = -1 }
        refreshPosition()
        updateClock()
    }

    /// No recording is shown: the clock stops and the old state is gone, so nothing acts on it.
    func clear() {
        state = nil
        speedChip.closePopover()
        updateClock()
    }

    /// Reads the source's position now (seek, pause, load).
    public func refreshPosition() {
        let position = source?.playbackPosition ?? 0
        waveform.setPosition(position)
        let duration = state?.duration ?? 0
        let second = Int(position.rounded(.down))
        if second != shownSecond || positionField.stringValue.isEmpty {
            shownSecond = second
            let width = positionField.intrinsicContentSize.width
            positionField.stringValue = PlayerTime.position(position, of: duration)
            if positionField.intrinsicContentSize.width != width { needsLayout = true }
            playButton.setAccessibilityValue(TranscriptPlayerState.spokenPosition(position, of: duration))
        }
        onFrame(position)
    }

    @objc func togglePlay() {
        guard let state else { return }
        if state.isPlaying { actions.pause() } else { actions.play() }
    }

    // MARK: Clock

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
        }
        updateClock()
    }

    @objc private func occlusionChanged() { updateClock() }

    /// The display link runs only while playing and visible; Reduce Motion steps every 250 ms with no glide.
    func updateClock() {
        let visible = window?.occlusionState.contains(.visible) ?? false
        let running = (state?.isPlaying ?? false) && visible
        if running, PlayerMotion.reduceMotion {
            displayLink?.invalidate()
            displayLink = nil
            if stepTimer == nil {
                let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshPosition() }
                }
                RunLoop.main.add(timer, forMode: .common)
                stepTimer = timer
            }
        } else if running {
            stepTimer?.invalidate()
            stepTimer = nil
            if displayLink == nil {
                let link = displayLink(target: self, selector: #selector(frame(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            displayLink?.invalidate()
            displayLink = nil
            stepTimer?.invalidate()
            stepTimer = nil
        }
    }

    /// True while a display link or the Reduce Motion step runs (tests: nil while paused and idle).
    public var isClockRunning: Bool { displayLink != nil || stepTimer != nil }

    @objc private func frame(_ link: CADisplayLink) {
        refreshPosition()
    }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let button: CGFloat = 28
        let contour = waveform.contourHeight
        playButton.frame = CGRect(x: 0, y: (contour - button) / 2, width: button, height: button)
        speedChip.frame = CGRect(x: bounds.width - 52, y: (contour - 24) / 2, width: 52, height: 24)
        positionField.sizeToFit()
        let positionWidth = max(positionField.frame.width, 92)
        positionField.frame = CGRect(
            x: speedChip.frame.minX - 8 - positionWidth, y: (contour - positionField.frame.height) / 2,
            width: positionWidth, height: positionField.frame.height)
        var waveX = playButton.frame.maxX + HaloTokens.Spacing.md
        if state?.meetingTracks == true {
            let lane = WaveformView.meetingLaneHeight
            let labels = [meLabel, othersLabel]
            for (index, label) in labels.enumerated() {
                label.sizeToFit()
                label.frame.origin = CGPoint(
                    x: waveX, y: CGFloat(index) * lane + (lane - label.frame.height) / 2)
            }
            waveX += labels.map { $0.frame.width }.max() ?? 0
            waveX += HaloTokens.Spacing.sm
        }
        waveform.frame = CGRect(
            x: waveX, y: 0, width: max(positionField.frame.minX - HaloTokens.Spacing.md - waveX, 40),
            height: waveform.intrinsicContentSize.height)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        positionField.textColor = HaloTokens.Color.ink2.nsColor
        meLabel.textColor = HaloTokens.Color.ink2.nsColor
        othersLabel.textColor = HaloTokens.Color.ink2.nsColor
    }
}

/// Play or Pause: a 28 pt graphite circle with the on-graphite glyph, graphite-hover and graphite-pressed fills, the
/// pointing-hand cursor and the system focus ring.
@MainActor final class PlayerPlayButton: NSButton {
    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            needsDisplay = true
        }
    }
    private var hovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .default
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
            owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = isHighlighted
        let token =
            !isEnabled
            ? HaloTokens.Color.sunken
            : (pressed
                ? HaloTokens.Color.graphitePressed
                : hovered ? HaloTokens.Color.graphiteHover : HaloTokens.Color.graphite)
        token.nsColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
        let name = isPlaying ? PlayerSymbols.pause : PlayerSymbols.play
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [HaloTokens.Color.onGraphite.nsColor]))
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return }
        let size = image.size
        let offset: CGFloat = isPlaying ? 0 : 1
        image.draw(
            in: NSRect(
                x: (bounds.width - size.width) / 2 + offset, y: (bounds.height - size.height) / 2, width: size.width,
                height: size.height))
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
}

/// The player row in SwiftUI, for screens built in SwiftUI (the meeting page). `onFrame` gets each frame's position; it
/// also runs while SwiftUI updates the row, so it must not change anything SwiftUI observes.
public struct TranscriptPlayerRow: NSViewRepresentable {
    public let state: TranscriptPlayerState
    public let actions: TranscriptPlayerActions
    public let source: (any TranscriptPlaybackSource)?
    private let onFrame: @MainActor (Double) -> Void

    public init(
        state: TranscriptPlayerState, actions: TranscriptPlayerActions, source: (any TranscriptPlaybackSource)?,
        onFrame: @escaping @MainActor (Double) -> Void = { _ in }
    ) {
        self.state = state
        self.actions = actions
        self.source = source
        self.onFrame = onFrame
    }

    public func makeNSView(context: Context) -> TranscriptPlayerView {
        TranscriptPlayerView(frame: .zero)
    }

    public func updateNSView(_ view: TranscriptPlayerView, context: Context) {
        view.source = source
        view.actions = actions
        view.onFrame = onFrame
        view.update(state: state)
    }
}
