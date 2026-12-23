import AppKit
import QuartzCore

/// The recorded-audio contour and the elapsed-time ruler under it (add-transcript-player D10). One filled contour,
/// never bars: ink-3 unplayed, ink played behind a mask whose right edge is the playhead. Drawn with Core Animation
/// layers; per frame only the playhead and the mask move. Never gold, and never animated except the playhead, the
/// played mask and the one draw-in.
@MainActor public final class WaveformView: NSView {
    public static let contourHeight: CGFloat = 36
    static let meetingLaneHeight: CGFloat = 24
    public static let rulerHeight: CGFloat = 16
    static let pointsPerColumn: CGFloat = 2
    static let bandHeight: CGFloat = 3
    static let hoveredBandHeight: CGFloat = 5
    static let bandGap: CGFloat = 2
    /// Masks use only alpha; any opaque token does.
    static var maskColor: CGColor { HaloTokens.Color.ink.nsColor.cgColor }

    weak var source: (any TranscriptPlaybackSource)?
    var seek: (Double) -> Void = { _ in }
    var scrubbing: (Bool) -> Void = { _ in }
    var engage: () -> Void = {}
    var togglePlay: () -> Void = {}

    private(set) var duration: Double = 0
    private(set) var position: Double = 0
    private var version = -1
    private var drawnWidth: CGFloat = -1
    private var segments: [PlayerSegment] = []
    private var marks: [PlayerMark] = []
    private var loading = false
    private var engaged = false
    private var drewIn = false
    private var meetingTracks = false
    var contourHeight: CGFloat { meetingTracks ? 2 * Self.meetingLaneHeight : Self.contourHeight }

    let contentLayer = CALayer()
    let unplayedLayer = CAShapeLayer()
    let playedLayer = CAShapeLayer()
    let playedMask = CALayer()
    let secondaryUnplayedLayer = CAShapeLayer()
    let secondaryPlayedLayer = CAShapeLayer()
    let secondaryPlayedMask = CALayer()
    let playheadLayer = CALayer()
    let hoverLayer = CALayer()
    let rulerLayer = CAShapeLayer()
    let bandLayer = CAShapeLayer()
    let playedBandLayer = CAShapeLayer()
    let playedBandMask = CALayer()
    let marksLayer = CAShapeLayer()
    let centerline = CALayer()
    private var labelLayers: [CATextLayer] = []
    private var hoveredSegment: Int?
    let hoverLabel = PlayerHoverLabel()
    private var trackingArea: NSTrackingArea?
    private var dragging = false

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    /// Tab reaches it only with keyboard navigation on, like a system slider, so a window never opens with its ring.
    public override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && super.canBecomeKeyView }
    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contourHeight + Self.rulerHeight)
    }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        playedLayer.mask = playedMask
        playedMask.backgroundColor = Self.maskColor
        secondaryPlayedLayer.mask = secondaryPlayedMask
        secondaryPlayedMask.backgroundColor = Self.maskColor
        playedBandLayer.mask = playedBandMask
        playedBandMask.backgroundColor = Self.maskColor
        for sublayer in [
            centerline, unplayedLayer, playedLayer, secondaryUnplayedLayer, secondaryPlayedLayer,
            rulerLayer, bandLayer, playedBandLayer, marksLayer,
        ] {
            contentLayer.addSublayer(sublayer)
        }
        layer?.addSublayer(contentLayer)
        layer?.addSublayer(hoverLayer)
        layer?.addSublayer(playheadLayer)
        hoverLayer.isHidden = true
        hoverLabel.isHidden = true
        addSubview(hoverLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback position")
        setAccessibilityHelp("Adjust to move through the recording.")
    }

    required init?(coder: NSCoder) { nil }

    // MARK: State

    func update(state: TranscriptPlayerState) {
        let nextDuration = max(state.duration, 0)
        let nextLoading = state.availability == .loading
        let changedMode = meetingTracks != state.meetingTracks
        let geometryChanged =
            duration != nextDuration || loading != nextLoading || changedMode
            || state.version != version || state.segments != segments || state.marks != marks
        duration = nextDuration
        loading = nextLoading
        meetingTracks = state.meetingTracks
        if changedMode {
            invalidateIntrinsicContentSize()
            setAccessibilityHelp(
                meetingTracks
                    ? "Adjust to move through both meeting tracks."
                    : "Adjust to move through the recording.")
        }
        segments = state.segments
        marks = state.marks
        let engagedChanged = state.isEngaged != engaged
        engaged = state.isEngaged
        if geometryChanged {
            version = state.version
            drawnWidth = -1
            needsLayout = true
        }
        if engagedChanged { applyPlayedTint(animated: true) }
        updateAccessibility()
    }

    /// Moves the playhead and the played mask with actions off (called once per frame while playing).
    func setPosition(_ seconds: Double) {
        position = min(max(seconds, 0), duration)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPlayhead()
        CATransaction.commit()
        updateAccessibility()
    }

    // MARK: Layout and drawing

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.frame = bounds
        for sublayer in [
            unplayedLayer, playedLayer, secondaryUnplayedLayer, secondaryPlayedLayer, rulerLayer,
            bandLayer, playedBandLayer, marksLayer,
        ] {
            sublayer.frame = bounds
        }
        centerline.frame = CGRect(x: 0, y: contourHeight / 2 - 0.5, width: bounds.width, height: 1)
        if bounds.width != drawnWidth { redraw() }
        layoutPlayhead()
        CATransaction.commit()
        applyColors()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func redraw() {
        drawnWidth = bounds.width
        let width = bounds.width
        guard width > 0 else { return }
        let columns = max(1, Int(width / Self.pointsPerColumn))
        let levels = loading ? [] : (source?.waveformLevels(columns: columns) ?? [])
        centerline.isHidden = meetingTracks || !levels.isEmpty || !loading
        let height = meetingTracks ? Self.meetingLaneHeight : contourHeight
        let path = Self.contour(levels: meetingTracks && levels.isEmpty ? [0] : levels, width: width, height: height)
        unplayedLayer.path = path
        playedLayer.path = path
        if meetingTracks {
            let secondary = loading ? [] : (source?.secondaryWaveformLevels(columns: columns) ?? [])
            let lower = CGMutablePath()
            lower.addPath(
                Self.contour(levels: secondary.isEmpty ? [0] : secondary, width: width, height: height),
                transform: CGAffineTransform(translationX: 0, y: height))
            secondaryUnplayedLayer.path = lower
            secondaryPlayedLayer.path = lower
        } else {
            secondaryUnplayedLayer.path = nil
            secondaryPlayedLayer.path = nil
        }
        drawRuler(width: width)
        if !levels.isEmpty, !drewIn {
            drewIn = true
            drawIn()
        }
    }

    /// One filled contour mirrored around the centerline, joined by quadratic curves, with a 1 pt floor.
    static func contour(levels: [Double], width: CGFloat, height: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard !levels.isEmpty else { return path }
        let middle = height / 2
        let step = width / CGFloat(levels.count)
        func half(_ level: Double) -> CGFloat { max(0.5, CGFloat(level) * (height / 2)) }
        let points = levels.enumerated().map { index, level in
            CGPoint(x: (CGFloat(index) + 0.5) * step, y: half(level))
        }
        path.move(to: CGPoint(x: 0, y: middle - half(levels[0])))
        var previous = CGPoint(x: 0, y: half(levels[0]))
        for point in points {
            let control = CGPoint(x: (previous.x + point.x) / 2, y: middle - previous.y)
            path.addQuadCurve(to: CGPoint(x: point.x, y: middle - point.y), control: control)
            previous = point
        }
        path.addLine(to: CGPoint(x: width, y: middle - previous.y))
        path.addLine(to: CGPoint(x: width, y: middle + previous.y))
        for point in points.reversed() {
            let control = CGPoint(x: (previous.x + point.x) / 2, y: middle + previous.y)
            path.addQuadCurve(to: CGPoint(x: point.x, y: middle + point.y), control: control)
            previous = point
        }
        path.addLine(to: CGPoint(x: 0, y: middle + half(levels[0])))
        path.closeSubpath()
        return path
    }

    /// 3 pt after its tick, or earlier where the label would run more than 8 pt past the wave's end.
    private static func labelX(of label: String, at tick: CGFloat, in width: CGFloat) -> CGFloat {
        let ink = (label as NSString).size(withAttributes: [.font: PlayerFonts.monoFont]).width
        return max(0, min(tick + 3, width + 8 - ink))
    }

    private func drawRuler(width: CGFloat) {
        for label in labelLayers { label.removeFromSuperlayer() }
        labelLayers = []
        let top = contourHeight + 1
        let ticks = path(width: width)
        rulerLayer.path = ticks
        let ticksSource = duration > 0 ? (source?.rulerTicks(width: Double(width)) ?? []) : []
        let scale = window?.backingScaleFactor ?? 2
        for tick in ticksSource {
            guard let label = tick.label else { continue }
            let text = CATextLayer()
            text.string = label
            text.font = PlayerFonts.mono
            text.fontSize = 11
            text.contentsScale = scale
            text.alignmentMode = .left
            text.frame = CGRect(
                x: Self.labelX(of: label, at: CGFloat(tick.x), in: width), y: top + 1, width: 56, height: 14)
            contentLayer.addSublayer(text)
            labelLayers.append(text)
        }
        // Chapter bands, or nothing (the baseline is in `rulerLayer`).
        let bands = CGMutablePath()
        if duration > 0, !segments.isEmpty {
            for (index, segment) in segments.enumerated() {
                let x0 = CGFloat(segment.start / duration) * width + (index == 0 ? 0 : Self.bandGap / 2)
                let x1 = CGFloat(segment.end / duration) * width - (index == segments.count - 1 ? 0 : Self.bandGap / 2)
                let height = index == hoveredSegment ? Self.hoveredBandHeight : Self.bandHeight
                let rect = CGRect(x: x0, y: contourHeight + 1, width: max(x1 - x0, 1), height: height)
                bands.addRoundedRect(in: rect, cornerWidth: height / 2, cornerHeight: height / 2)
            }
        }
        bandLayer.path = bands
        playedBandLayer.path = bands
        let markPath = CGMutablePath()
        if duration > 0 {
            for mark in marks {
                let x = CGFloat(mark.time / duration) * width
                markPath.addRect(CGRect(x: x - 0.5, y: contourHeight - 5, width: 1, height: 6))
            }
        }
        marksLayer.path = markPath
    }

    /// The ruler's tick marks and, without chapters, its 1 pt baseline.
    private func path(width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let top = contourHeight + 1
        if segments.isEmpty { path.addRect(CGRect(x: 0, y: top, width: width, height: 1)) }
        guard duration > 0 else { return path }
        for tick in source?.rulerTicks(width: Double(width)) ?? [] {
            // A tick before its label runs beside all of it: at 6 pt it read as an apostrophe before the digits.
            let isBefore = tick.label.map { Self.labelX(of: $0, at: CGFloat(tick.x), in: width) > CGFloat(tick.x) }
            let height: CGFloat = isBefore == true ? Self.rulerHeight - 1 : 4
            path.addRect(CGRect(x: CGFloat(tick.x) - 0.5, y: top, width: 1, height: height))
        }
        return path
    }

    private func layoutPlayhead() {
        let x = duration > 0 ? CGFloat(position / duration) * bounds.width : 0
        let tinted = engaged
        playedMask.frame = CGRect(x: 0, y: 0, width: tinted ? x : 0, height: bounds.height)
        secondaryPlayedMask.frame = playedMask.frame
        playedBandMask.frame = playedMask.frame
        playheadLayer.frame = CGRect(x: x - 0.75, y: -2, width: 1.5, height: contourHeight + 4)
        playheadLayer.isHidden = duration <= 0 || loading
    }

    private func applyPlayedTint(animated: Bool) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.4
        fade.toValue = 1
        fade.duration = HaloTokens.Motion.quick
        let animated = animated && !PlayerMotion.reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The mask empties at once, so the tint that was there fades out on copies of the played layers.
        if animated, !engaged { fadePlayedOut() }
        layoutPlayhead()
        CATransaction.commit()
        if animated, engaged {
            playedLayer.add(fade, forKey: "engage")
            if meetingTracks { secondaryPlayedLayer.add(fade, forKey: "engage") }
        }
    }

    /// Copies of the played contour and band, as masked now, that fade to nothing and go away (end of playback).
    private func fadePlayedOut() {
        for (played, mask) in [
            (playedLayer, playedMask), (secondaryPlayedLayer, secondaryPlayedMask), (playedBandLayer, playedBandMask),
        ] {
            guard let path = played.path, !path.isEmpty, mask.frame.width > 0 else { continue }
            let copy = CAShapeLayer()
            copy.name = Self.fadingName
            copy.frame = played.frame
            copy.path = path
            copy.fillColor = played.fillColor
            let copyMask = CALayer()
            copyMask.backgroundColor = Self.maskColor
            copyMask.frame = mask.frame
            copy.mask = copyMask
            copy.opacity = 0
            contentLayer.insertSublayer(copy, above: played)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = HaloTokens.Motion.quick
            CATransaction.begin()
            CATransaction.setCompletionBlock { copy.removeFromSuperlayer() }
            copy.add(fade, forKey: "disengage")
            CATransaction.commit()
        }
    }

    static let fadingName = "played-fading"

    /// The timeline draws in once per load: a left-to-right mask sweep over `drawOn`, or a fade under Reduce Motion.
    private func drawIn() {
        if PlayerMotion.reduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = HaloTokens.Motion.reduceMotionFade
            contentLayer.add(fade, forKey: "drawIn")
            return
        }
        let mask = CALayer()
        mask.backgroundColor = Self.maskColor
        mask.anchorPoint = CGPoint(x: 0, y: 0)
        mask.frame = contentLayer.bounds.insetBy(dx: 0, dy: -8)
        contentLayer.mask = mask
        let sweep = CABasicAnimation(keyPath: "bounds.size.width")
        sweep.fromValue = 0
        sweep.toValue = mask.bounds.width
        sweep.duration = HaloTokens.Motion.drawOn
        sweep.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.contentLayer.mask = nil }
        mask.add(sweep, forKey: "drawIn")
        CATransaction.commit()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            unplayedLayer.fillColor = HaloTokens.Color.ink3.nsColor.cgColor
            playedLayer.fillColor = HaloTokens.Color.ink.nsColor.cgColor
            secondaryUnplayedLayer.fillColor = HaloTokens.Color.ink3.nsColor.cgColor
            secondaryPlayedLayer.fillColor = HaloTokens.Color.ink2.nsColor.cgColor
            playheadLayer.backgroundColor = HaloTokens.Color.ink.nsColor.cgColor
            hoverLayer.backgroundColor = HaloTokens.Color.border.nsColor.cgColor
            rulerLayer.fillColor = HaloTokens.Color.border.nsColor.cgColor
            bandLayer.fillColor = HaloTokens.Color.border.nsColor.cgColor
            playedBandLayer.fillColor = HaloTokens.Color.ink3.nsColor.cgColor
            marksLayer.fillColor = HaloTokens.Color.ink.nsColor.cgColor
            centerline.backgroundColor = HaloTokens.Color.border.nsColor.cgColor
            for label in labelLayers { label.foregroundColor = HaloTokens.Color.ink3.nsColor.cgColor }
        }
    }

    // MARK: Pointer

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    func seconds(atX x: CGFloat) -> Double {
        guard bounds.width > 0 else { return 0 }
        return min(max(Double(x / bounds.width) * duration, 0), duration)
    }

    /// The chapter under `point`, when the pointer is on the chapter bar.
    func segment(at point: CGPoint) -> Int? {
        guard !segments.isEmpty, point.y >= contourHeight - 2, point.y <= contourHeight + 8 else {
            return nil
        }
        let time = seconds(atX: point.x)
        return segments.firstIndex { time >= $0.start && time < $0.end }
            ?? (time >= duration ? segments.count - 1 : nil)
    }

    /// The hover read-out's text: the time and up to six words, or a chapter's title and range, and whether the
    /// title is people's words (SF Pro) rather than a model's (New York).
    func hoverText(at point: CGPoint) -> (text: String, isChapter: Bool, isSpoken: Bool) {
        if let index = segment(at: point) {
            let segment = segments[index]
            return (
                "\(segment.title) \u{00B7} \(PlayerTime.elapsed(segment.start)) to \(PlayerTime.elapsed(segment.end))",
                true, segment.isSpoken
            )
        }
        let time = seconds(atX: point.x)
        let words = source?.spokenWords(near: time) ?? []
        let elapsed = PlayerTime.elapsed(time)
        return (words.isEmpty ? elapsed : "\(elapsed) \u{00B7} \(words.joined(separator: " "))", false, false)
    }

    public override func mouseEntered(with event: NSEvent) {
        engage()
    }

    public override func mouseMoved(with event: NSEvent) {
        guard duration > 0, !loading else { return }
        let point = convert(event.locationInWindow, from: nil)
        showHover(at: point)
    }

    public override func mouseExited(with event: NSEvent) {
        hideHover()
    }

    /// The hover line and read-out at `point` (the pointer's position; public for the Debug snapshot fixtures).
    public func showHover(at point: CGPoint) {
        let hovered = segment(at: point)
        if hovered != hoveredSegment {
            hoveredSegment = hovered
            drawnWidth = -1
            needsLayout = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = CGRect(x: point.x - 0.5, y: 0, width: 1, height: contourHeight)
        hoverLayer.isHidden = false
        CATransaction.commit()
        let (text, isChapter, isSpoken) = hoverText(at: point)
        hoverLabel.show(text: text, chapter: isChapter, spoken: isSpoken, centeredAt: point.x, in: bounds.width)
    }

    /// Points at the chapter bar `seconds` in (Debug snapshot fixtures: a meeting's player sits inside SwiftUI).
    public func showChapterHover(at seconds: Double) {
        guard duration > 0 else { return }
        showHover(at: CGPoint(x: CGFloat(seconds / duration) * bounds.width, y: contourHeight + 2))
    }

    func hideHover() {
        hoverLayer.isHidden = true
        hoverLabel.hide()
        if hoveredSegment != nil {
            hoveredSegment = nil
            drawnWidth = -1
            needsLayout = true
        }
    }

    public override func mouseDown(with event: NSEvent) {
        guard duration > 0, !loading else { return }
        window?.makeFirstResponder(self)
        engage()
        let point = convert(event.locationInWindow, from: nil)
        if let index = segment(at: point) {
            seek(segments[index].start)
            return
        }
        dragging = false
        seek(seconds(atX: point.x))
    }

    public override func mouseDragged(with event: NSEvent) {
        guard duration > 0, !loading else { return }
        if !dragging {
            dragging = true
            scrubbing(true)
        }
        let point = convert(event.locationInWindow, from: nil)
        seek(seconds(atX: point.x))
        showHover(at: point)
    }

    public override func mouseUp(with event: NSEvent) {
        if dragging {
            dragging = false
            scrubbing(false)
        }
    }

    // MARK: Keyboard (focused contour, D13)

    public override func keyDown(with event: NSEvent) {
        guard duration > 0 else { return super.keyDown(with: event) }
        if event.keyCode == 123 || event.keyCode == 124, event.modifierFlags.contains(.option) {
            // The previous or next word; nothing to move to in an untimed recording (D13).
            if let start = source?.wordStart(from: position, forward: event.keyCode == 124) { seek(start) }
            return
        }
        switch event.keyCode {
        case 123: seek(max(position - 5, 0))
        case 124: seek(min(position + 5, duration))
        case 115: seek(0)
        case 119: seek(duration)
        case 49: togglePlay()
        default: super.keyDown(with: event)
        }
    }

    public override var focusRingMaskBounds: NSRect { bounds }
    public override func drawFocusRingMask() { bounds.fill() }

    // MARK: Accessibility (D14)

    private func updateAccessibility() {
        setAccessibilityValue(TranscriptPlayerState.spokenPosition(position, of: duration))
    }

    public override func accessibilityPerformIncrement() -> Bool {
        seek(min(position + 5, duration))
        return true
    }

    public override func accessibilityPerformDecrement() -> Bool {
        seek(max(position - 5, 0))
        return true
    }

    public override func accessibilityChildren() -> [Any]? {
        guard duration > 0, bounds.width > 0 else { return [] }
        var children: [Any] = []
        for (index, segment) in segments.enumerated() {
            let element = PlayerSeekElement { [weak self] in self?.seek(segment.start) }
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            element.setAccessibilityLabel(
                "Chapter \(index + 1) of \(segments.count), \(segment.title), "
                    + "\(PlayerTime.elapsed(segment.start)) to \(PlayerTime.elapsed(segment.end))")
            let x0 = CGFloat(segment.start / duration) * bounds.width
            let x1 = CGFloat(segment.end / duration) * bounds.width
            let local = CGRect(x: x0, y: contourHeight, width: x1 - x0, height: 6)
            if let window { element.setAccessibilityFrame(window.convertToScreen(convert(local, to: nil))) }
            children.append(element)
        }
        for mark in marks {
            let element = PlayerSeekElement { [weak self] in self?.seek(mark.time) }
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            element.setAccessibilityLabel(mark.accessibilityLabel)
            let x = CGFloat(mark.time / duration) * bounds.width
            let local = CGRect(x: x - 4, y: contourHeight - 6, width: 8, height: 8)
            if let window { element.setAccessibilityFrame(window.convertToScreen(convert(local, to: nil))) }
            children.append(element)
        }
        return children
    }
}

/// A chapter or a mark for VoiceOver: a button that seeks to its time (D10).
final class PlayerSeekElement: NSAccessibilityElement {
    private let seek: @MainActor @Sendable () -> Void

    init(seek: @escaping @MainActor @Sendable () -> Void) {
        self.seek = seek
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let seek = seek
        MainActor.assumeIsolated { seek() }
        return true
    }
}

/// The hover read-out: a small label on `surface` with the popover shadow and no stroke.
@MainActor final class PlayerHoverLabel: NSView {
    private let field = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = HaloTokens.Radius.md
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        addSubview(field)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = HaloTokens.Color.surface.nsColor.cgColor
        }
    }

    /// A chapter's title is New York when a model wrote it, SF Pro when it is the first words said.
    func show(text: String, chapter: Bool, spoken: Bool = false, centeredAt x: CGFloat, in width: CGFloat) {
        field.font =
            !chapter
            ? PlayerFonts.monoFont
            : spoken
                ? NSFont.systemFont(ofSize: 12)
                : NSFont(
                    descriptor: NSFont.systemFont(ofSize: 12).fontDescriptor.withDesign(.serif)
                        ?? NSFont.systemFont(ofSize: 12).fontDescriptor, size: 12)
        field.textColor = HaloTokens.Color.ink.nsColor
        field.stringValue = text
        field.sizeToFit()
        // 20 pt tall and 2 pt above the wave: it stays inside the 24 pt under the line above.
        let size = CGSize(width: min(field.frame.width + 16, max(width, 120)), height: 20)
        field.frame = CGRect(
            x: 8, y: (size.height - field.frame.height) / 2, width: size.width - 16, height: field.frame.height)
        let originX = min(max(x - size.width / 2, 0), max(width - size.width, 0))
        frame = CGRect(x: originX, y: -size.height - 2, width: size.width, height: size.height)
        viewDidChangeEffectiveAppearance()
        if isHidden {
            isHidden = false
            if !PlayerMotion.reduceMotion {
                alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = HaloTokens.Motion.quick
                    animator().alphaValue = 1
                }
            } else {
                alphaValue = 1
            }
        }
    }

    func hide() {
        isHidden = true
    }

    /// The read-out's typeface, for the tests.
    var font: NSFont? { field.font }

    override var isFlipped: Bool { true }
}

/// The player's fonts: Martian Mono 11 for times and speeds.
@MainActor enum PlayerFonts {
    static let monoFont: NSFont = {
        let ct = HaloFonts.ctFont(for: HaloTokens.Typography.monoMeta)
        let descriptor = CTFontCopyFontDescriptor(ct) as NSFontDescriptor
        return NSFont(descriptor: descriptor, size: 11)
            ?? NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    }()

    static var mono: CTFont { monoFont as CTFont }
}

/// The system's Reduce Motion and Increase Contrast, read when needed; tests override them.
@MainActor public enum PlayerMotion {
    public static var override: Bool?
    public static var contrastOverride: Bool?

    public static var reduceMotion: Bool {
        override ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public static var increaseContrast: Bool {
        contrastOverride ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
}
