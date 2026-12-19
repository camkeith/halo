import AppKit
import QuartzCore

/// The live hourglass. Listening fills it from the bottom under a liquid edge that laps only while the level changes
/// (`LiquidSurface`); every other state's edge is flat. Writing strokes one gold streak around the
/// centerline. Ready fills the lower lobe and turns the ribbon halfway, once, while the fill mask stays
/// upright. Paused freezes the mask and fades to ink-3. A notice is the still ink-3 ribbon with no gold. No shadow
/// and no filter: gold is the ribbon, not a glow. A model with `reduceMotion` set gets per-state stills instead:
/// the level steps without easing, writing is the full matte gold ribbon, ready plays no turn and paused does not fade.
/// In rehearsal (the onboarding demo and practice, which do not listen) the same shapes and motion draw in
/// `HourglassPalette.rehearsal`, never gold (add-onboarding-shortcuts D6).
final class HourglassMarkView: NSView {
    var level: (@MainActor () -> Double)?
    var meterActivity: NotchMeterActivity?
    private var silence = SilencePause()
    /// The undrawn ribbon's opacity while gold: the bar's token, or `island.ghostOpacity` on black
    /// (improve-notch-island D11).
    var ghostOpacity: CGFloat = FloatingBarMotion.ghostOpacity {
        didSet {
            guard ghostOpacity != oldValue, ghost.animation(forKey: "opacity") == nil else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if ghost.opacity > 0 { ghost.opacity = Float(ghostOpacity) }
            CATransaction.commit()
        }
    }
    /// The ghost layer's current model opacity, for tests.
    var ghostLayerOpacity: Float { ghost.opacity }
    var rehearsal = false {
        didSet {
            guard rehearsal != oldValue else { return }
            applyColors(gold: colorsAreGold)
        }
    }
    private var palette: HourglassPalette { HourglassPalette.of(rehearsal: rehearsal) }

    /// The ribbon's height in points, centred in the bounds. Paths are rebuilt at this size, never scaled by a
    /// layer transform. Timings do not change with size.
    var ribbonHeight: CGFloat = HourglassSamples.canvas {
        didSet {
            guard ribbonHeight != oldValue else { return }
            applyGeometry()
            layoutLayers()
            flatWaterline = nil
            setFill(fillFraction)
            if streakWanted {
                stopStreak()
                startStreak()
            }
            needsLayout = true
        }
    }
    /// True while the display link samples the level (listening only).
    var isSampling: Bool { link != nil }
    private var kind: FloatingBarKind?
    private var warmingSince: TimeInterval?
    private var reduced = false
    /// The fill the level mask shows, kept so a new ribbon height can redraw it.
    private var fillFraction: CGFloat = 0
    /// The fill's mean waterline in points from the bottom of the ribbon box.
    var fillHeight: CGFloat { ribbonHeight * fillFraction }
    /// The liquid edge. Only the display link steps it, so every frame the link does not drive is flat.
    private(set) var surface = LiquidSurface()
    /// The edge's sample points, reused every frame.
    private var edgeSamples = LiquidSurface.sampleBuffer()
    /// The waterline of the flat edge on screen, so an unchanged flat edge writes nothing. Nil while it is a wave.
    private var flatWaterline: CGFloat?
    /// True while finalizing is still showing the listening ribbon, before the streak.
    private var holdingFill = false
    /// The ribbon height to keep during that hold.
    private var heldFill: CGFloat = 0
    /// The last loudness sample the link drew. The stopped floor is never stored here.
    private var sampledFill: CGFloat?
    // The internal layers below are exposed for LiveMarkTests.
    let host = CALayer()
    /// Ribbon geometry that turns. The fill mask is not in this layer.
    let turn = CALayer()
    let ghost = CAGradientLayer()
    private let ghostMask = CAShapeLayer()
    let ink = CAShapeLayer()
    /// Stays axis-aligned. Its mask is the lower-lobe window.
    private let goldWindow = CALayer()
    /// Covers the whole ribbon box. The waterline is in its path.
    let levelMask = CAShapeLayer()
    /// The gold ribbon, turned with `turn` and clipped by `levelMask`.
    private let goldTurn = CALayer()
    let gold = CAGradientLayer()
    private let goldMask = CAShapeLayer()
    private let streakHost = CALayer()
    private let streakMask = CAShapeLayer()
    private(set) var streaks: [CAShapeLayer] = []
    /// The hover trace: the centerline in ink, clipped by the ribbon. Empty except while it draws.
    let trace = CAShapeLayer()
    private let traceMask = CAShapeLayer()
    /// The last trace asked for, so a SwiftUI update never replays one.
    var traceCount = 0 {
        didSet { if traceCount > oldValue { playTrace() } }
    }
    nonisolated(unsafe) private var link: CADisplayLink?
    #if DEBUG
        var hasRunningDisplayLink: Bool { link?.isPaused == false }
    #endif
    private var colorsAreGold = true
    /// Kept when the view leaves its window, so the streak can resume without another model update.
    private var streakWanted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        build()
    }

    required init?(coder: NSCoder) { nil }

    deinit { link?.invalidate() }

    override func layout() {
        super.layout()
        layoutLayers()
        if holdingFill {
            setFill(heldFill)
        } else if case .listening = kind, warmingSince == nil {
            setFillFromLevel()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for layer in allLayers {
            layer.contentsScale = scale
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopLink()
            stopStreak()
        } else {
            restoreMotion()
        }
        viewDidChangeBackingProperties()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(gold: colorsAreGold)
    }

    func apply(_ model: FloatingBarModel, warmingSince: TimeInterval? = nil) {
        // A meeting draws the Listening fill or the Paused freeze; its timer and level never restart the motion.
        var model = model
        model.kind = model.kind.glyphKind
        if host.bounds.isEmpty { layoutLayers() }
        let previous = kind
        let wasHolding = holdingFill
        let wasReduced = reduced
        let hold = Self.holdsListeningFill(model)
        if hold, !wasHolding {
            // The link has the ribbon on screen. model.fill is the reducer's freeze, used when
            // this view has not sampled (built during the wait).
            heldFill = sampledFill ?? model.fill
        }
        holdingFill = hold
        kind = model.kind
        reduced = model.reduceMotion
        let warmingChanged = self.warmingSince != warmingSince
        self.warmingSince = warmingSince
        if warmingChanged, warmingSince == nil {
            levelMask.removeAnimation(forKey: "drawOn")
            // A pause or release during warmup must not freeze the expanded warmup mask.
            setFill(model.fill)
        }
        guard previous != model.kind || wasReduced != reduced || warmingChanged else {
            if case .listening = model.kind, hold != wasHolding {
                if hold {
                    stopLink()
                    setFill(heldFill)
                } else {
                    setFillFromLevel()
                    startLink()
                }
            } else if case .writing = model.kind, !reduced, streakWanted != model.showStreak {
                streakWanted = model.showStreak
                if model.showStreak { startStreak() } else { stopStreak() }
            }
            return
        }
        trace.removeAnimation(forKey: "trace")
        switch model.kind {
        case .listening:
            if let warmingSince {
                showWarming(since: warmingSince)
            } else {
                showListening()
            }
        case .writing where reduced:
            showReducedWriting()
        case .writing where model.showStreak:
            showWriting()
        case .writing:
            showWriting(streak: false)
        case .ready:
            showReady()
        case .paused:
            showPaused(frozenFill: sampledFill ?? model.fill)
        case .notice, .meetingNotice:
            showWriting(streak: false)
        case .hidden, .meeting:
            stopLink()
            streakWanted = false
            stopStreak()
        }
    }

    // MARK: States

    private func showGoldRibbon() {
        streakWanted = false
        stopStreak()
        resetTurn()
        removeColorFades()
        colorsAreGold = true
        applyColors(gold: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ghost.opacity = Float(ghostOpacity)
        gold.opacity = 1
        ink.opacity = 0
        goldWindow.isHidden = false
        CATransaction.commit()
    }

    private func showWarming(since start: TimeInterval) {
        stopLink()
        sampledFill = nil
        showGoldRibbon()
        // Grow the gold mask symmetrically from a visible waist on the first frame, without a meter link.
        setFill(1)
        let waist = 3 * scaleFactor
        let draw = CABasicAnimation(keyPath: "path")
        draw.fromValue = CGPath(
            rect: CGRect(x: 0, y: (ribbonHeight - waist) / 2, width: ribbonHeight, height: waist), transform: nil)
        draw.toValue = CGPath(rect: CGRect(x: 0, y: 0, width: ribbonHeight, height: ribbonHeight), transform: nil)
        draw.beginTime = levelMask.convertTime(start, from: nil)
        draw.duration = HaloTokens.Motion.drawOn
        // Hold the final frame until Listening takes over; it removes this animation before metering.
        draw.fillMode = .both
        draw.isRemovedOnCompletion = false
        levelMask.add(draw, forKey: "drawOn")
    }

    private func showListening() {
        showGoldRibbon()
        if holdingFill {
            stopLink()
            setFill(heldFill)
        } else {
            setFillFromLevel()
            startLink()
        }
    }

    private func showWriting(streak: Bool = true) {
        stopLink()
        resetTurn()
        removeColorFades()
        colorsAreGold = false
        applyColors(gold: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ghost.opacity = 0
        gold.opacity = 0
        ink.opacity = 1
        CATransaction.commit()
        streakWanted = streak
        if streak { startStreak() } else { stopStreak() }
    }

    /// Reduce Motion's writing still: the full matte gold ribbon, like the bar's processing glyph, so it never
    /// reads as the ink-3 failure still.
    private func showReducedWriting() {
        stopLink()
        streakWanted = false
        stopStreak()
        resetTurn()
        removeColorFades()
        colorsAreGold = true
        applyColors(gold: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ghost.opacity = 0
        gold.opacity = 1
        ink.opacity = 0
        goldWindow.isHidden = false
        CATransaction.commit()
        setFill(1)
    }

    private func showReady() {
        stopLink()
        streakWanted = false
        stopStreak()
        removeColorFades()
        colorsAreGold = true
        applyColors(gold: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ghost.opacity = Float(ghostOpacity)
        gold.opacity = 1
        ink.opacity = 0
        goldWindow.isHidden = false
        CATransaction.commit()
        setFill(FloatingBarMotion.lowerLobeFraction)
        if reduced {
            resetTurn()
        } else {
            playTurn()
        }
    }

    /// `frozenFill` is the last sampled fill, or the model's for a new view that never sampled (a Reduce Motion
    /// change while paused builds one), so the frozen meter is never empty.
    private func showPaused(frozenFill: CGFloat) {
        stopLink()
        streakWanted = false
        stopStreak()
        setFill(frozenFill)
        if reduced {
            removeColorFades()
            colorsAreGold = false
            let inkColor = resolve(HaloTokens.Color.ink3)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ghost.colors = [inkColor, inkColor]
            ghost.opacity = Float(ghostOpacity)
            gold.colors = [inkColor, inkColor]
            gold.opacity = 1
            ink.opacity = 0
            CATransaction.commit()
        } else {
            fadeFillsToInk()
        }
    }

    // MARK: Layers

    private var allLayers: [CALayer] {
        [
            host, turn, ghost, ghostMask, ink, goldWindow, levelMask, goldTurn, gold, goldMask, streakHost, streakMask,
            trace, traceMask,
        ] + streaks
    }

    private func build() {
        host.masksToBounds = false
        turn.masksToBounds = false
        goldWindow.masksToBounds = false
        layer?.addSublayer(host)
        host.addSublayer(turn)
        ghostMask.fillRule = .nonZero
        ghostMask.fillColor = NSColor.black.cgColor
        ghostMask.shadowOpacity = 0
        ghost.mask = ghostMask
        ghost.shadowOpacity = 0
        configureGradient(ghost)
        turn.addSublayer(ghost)
        ink.fillRule = .nonZero
        ink.shadowOpacity = 0
        turn.addSublayer(ink)
        goldMask.fillRule = .nonZero
        goldMask.fillColor = NSColor.black.cgColor
        goldMask.shadowOpacity = 0
        gold.mask = goldMask
        gold.shadowOpacity = 0
        configureGradient(gold)
        goldWindow.mask = levelMask
        levelMask.fillRule = .nonZero
        levelMask.fillColor = NSColor.black.cgColor
        levelMask.shadowOpacity = 0
        goldWindow.addSublayer(goldTurn)
        goldTurn.addSublayer(gold)
        host.addSublayer(goldWindow)
        streakMask.fillColor = NSColor.black.cgColor
        streakMask.shadowOpacity = 0
        streakHost.mask = streakMask
        streakHost.isHidden = true
        turn.addSublayer(streakHost)
        traceMask.fillColor = NSColor.black.cgColor
        trace.mask = traceMask
        trace.fillColor = nil
        trace.lineCap = .round
        trace.lineJoin = .round
        trace.shadowOpacity = 0
        trace.opacity = 0
        host.addSublayer(trace)
        syncStreakLayers(3)
        applyGeometry()
        applyColors(gold: true)
    }

    /// Above this ribbon height the mark draws the thick master's silhouette (ribbon and inner faces), so a large
    /// live mark has the glossy mark's weight; the brand keeps its optical small renditions up to 32 pt.
    /// The writing streak widens with that silhouette. At this height and below it keeps the 18 pt widths.
    static let silhouetteAbove: CGFloat = 32

    /// The ribbon, its masks and the centerline at `ribbonHeight`, scaled from the 18 pt samples.
    private func applyGeometry() {
        var scale = CGAffineTransform(scaleX: scaleFactor, y: scaleFactor)
        let outline = ribbonHeight > Self.silhouetteAbove ? HourglassPath.silhouette() : nil
        let ribbon = (outline ?? HourglassPath.ribbon()).copy(using: &scale)
        let line = HourglassPath.centerline().copy(using: &scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [ghostMask, ink, goldMask, streakMask, traceMask] {
            shape.path = ribbon
        }
        for shape in streaks + [trace] {
            shape.path = line
        }
        trace.lineWidth = FloatingBarMotion.streakWidths.0 * scaleFactor
        CATransaction.commit()
    }

    private var scaleFactor: CGFloat { ribbonHeight / HourglassSamples.canvas }

    private func layoutLayers() {
        guard let root = layer else { return }
        let side = ribbonHeight
        let box = CGRect(
            x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let local = CGRect(x: 0, y: 0, width: side, height: side)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(host, in: box)
        for sub in [
            turn, ghost, ghostMask, ink, goldWindow, levelMask, goldTurn, gold, goldMask, streakHost, streakMask,
            trace, traceMask,
        ] + streaks {
            place(sub, in: local)
        }
        root.masksToBounds = false
        CATransaction.commit()
    }

    /// Bounds and position, not frame: frame fights a transform that is already turning.
    private func place(_ layer: CALayer, in box: CGRect) {
        layer.bounds = CGRect(origin: .zero, size: box.size)
        layer.position = CGPoint(x: box.midX, y: box.midY)
    }

    private func configureGradient(_ gradient: CAGradientLayer) {
        // Unit space is bottom-left. The first stop is the top of the ribbon (mark-light).
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
    }

    /// `gold` is the fill state (listening, ready); otherwise the writing body color. Rehearsal swaps the tokens.
    private func applyColors(gold useGold: Bool) {
        let palette = palette
        let bodyColor = resolve(palette.body)
        let colors = useGold ? palette.fill.map(resolve) : [bodyColor, bodyColor]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ghost.colors = colors
        gold.colors = colors
        ink.fillColor = bodyColor
        let streak = resolve(palette.streak)
        for shape in streaks {
            shape.strokeColor = streak
        }
        CATransaction.commit()
    }

    private func resolve(_ token: ColorToken) -> CGColor {
        // The CGColor is taken inside the block: a dynamic colour resolves against the current appearance.
        var color = token.nsColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = token.nsColor.cgColor
        }
        return color
    }

    /// Fills to `fill` under a flat edge: every state but live listening.
    private func setFill(_ fill: CGFloat) {
        fillFraction = min(1, max(0, fill))
        flattenEdge()
    }

    private func flattenEdge() {
        surface.reset()
        drawFill()
    }

    /// Follows the level. Only a display link frame passes its time and moves the surface; a layout pass redraws it.
    private func setFillFromLevel(frame time: TimeInterval? = nil) {
        let reading = level?() ?? FloatingBarMotion.stoppedLevelDBFS
        // stop() and pauseInput() assign the floor at once. A live meter reaches empty through -60 first.
        if reading.isFinite, reading > FloatingBarMotion.stoppedLevelDBFS {
            fillFraction = FloatingBarReducer.fillFraction(reading)
            sampledFill = fillFraction
        }
        // The held fill still steps the surface, so a wave never freezes under a stopped meter.
        if let time, !reduced { surface.step(fill: fillFraction, at: time) }
        drawFill()
    }

    private func drawFill() {
        let waterline = fillHeight
        let amplitude = surface.amplitude(waterline: waterline, ribbonHeight: ribbonHeight)
        guard amplitude > 0 || flatWaterline != waterline else { return }
        flatWaterline = amplitude > 0 ? nil : waterline
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        levelMask.path = LiquidSurface.path(
            side: ribbonHeight, waterline: waterline, amplitude: amplitude, phase: surface.phase,
            samples: &edgeSamples)
        CATransaction.commit()
    }

    private func fadeFillsToInk() {
        let inkColor = resolve(HaloTokens.Color.ink3)
        colorsAreGold = false
        fade(ghost, color: inkColor, opacity: Float(ghostOpacity))
        fade(gold, color: inkColor, opacity: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ink.opacity = 0
        CATransaction.commit()
    }

    private func fade(_ gradient: CAGradientLayer, color: CGColor, opacity: Float) {
        let colors = [color, color]
        let colorAnim = CABasicAnimation(keyPath: "colors")
        colorAnim.fromValue = gradient.presentation()?.colors ?? gradient.colors
        colorAnim.toValue = colors
        colorAnim.duration = FloatingBarMotion.pausedSettle
        colorAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = gradient.presentation()?.opacity ?? gradient.opacity
        fade.toValue = opacity
        fade.duration = FloatingBarMotion.pausedSettle
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = colors
        gradient.opacity = opacity
        CATransaction.commit()
        gradient.add(colorAnim, forKey: "colors")
        gradient.add(fade, forKey: "opacity")
    }

    private func removeColorFades() {
        for gradient in [ghost, gold] {
            gradient.removeAnimation(forKey: "colors")
            gradient.removeAnimation(forKey: "opacity")
        }
    }

    private func playTurn() {
        guard turn.animation(forKey: "turn") == nil else { return }
        let end = CATransform3DMakeRotation(FloatingBarMotion.readyTurnRadians, 0, 0, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [turn, goldTurn] {
            layer.add(turnAnimation(to: end), forKey: "turn")
            layer.transform = end
        }
        CATransaction.commit()
    }

    private func turnAnimation(to end: CATransform3D) -> CABasicAnimation {
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = CATransform3DIdentity
        anim.toValue = end
        anim.duration = FloatingBarMotion.readyTurn
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        return anim
    }

    /// Draws the ribbon on along its path in ink, then fades back to the state underneath. One pass, no loop.
    private func playTrace() {
        guard kind?.tracesOnHover == true, !reduced else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = FloatingBarMotion.hoverTrace
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        draw.fillMode = .forwards
        let total = FloatingBarMotion.hoverTrace + HaloTokens.Motion.hoverOut
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, NSNumber(value: FloatingBarMotion.hoverTrace / total), 1]
        fade.duration = total
        let pass = CAAnimationGroup()
        pass.animations = [draw, fade]
        pass.duration = total
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trace.strokeColor = resolve(HaloTokens.Color.ink)
        CATransaction.commit()
        trace.add(pass, forKey: "trace")
    }

    private func resetTurn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [turn, goldTurn] {
            layer.removeAnimation(forKey: "turn")
            layer.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }

    /// One gold streak on the centerline, with no shadow. The head is wider than the ribbon, so the mask clips a
    /// clean segment and the tail narrows. On the thick silhouette the same head, middle and tail grow together,
    /// and the taper is filled in so each step is at most a point.
    private func startStreak() {
        let length = max(HourglassPath.metrics().centerlineLength * scaleFactor, 1)
        let strokes = streakStrokes(length: length)
        syncStreakLayers(strokes.count)
        let mark = resolve(palette.streak)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        streakHost.isHidden = false
        for (shape, stroke) in zip(streaks, strokes) {
            shape.lineWidth = stroke.width
            let gap = max(length - stroke.dash, 1)
            shape.lineDashPattern = [NSNumber(value: Double(stroke.dash)), NSNumber(value: Double(gap))]
            shape.lineDashPhase = stroke.phase
            shape.opacity = 1
            shape.strokeColor = mark
        }
        CATransaction.commit()
        for (shape, stroke) in zip(streaks, strokes) {
            guard shape.animation(forKey: "dash") == nil else { continue }
            let anim = CABasicAnimation(keyPath: "lineDashPhase")
            anim.fromValue = stroke.phase
            anim.toValue = stroke.phase - length
            anim.duration = FloatingBarMotion.streakLoop
            anim.timingFunction = CAMediaTimingFunction(name: .linear)
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            shape.add(anim, forKey: "dash")
        }
    }

    /// Head, middle and tail. Dash length and phase are fractions of the head dash, matching the 18 pt streak.
    private func streakStrokes(length: CGFloat) -> [StreakStroke] {
        let scale = scaleFactor
        let growth = ribbonHeight > Self.silhouetteAbove ? HourglassPath.writingStreakGrowth : 1
        let authored = [
            FloatingBarMotion.streakWidths.0, FloatingBarMotion.streakWidths.1, FloatingBarMotion.streakWidths.2,
        ]
        let dashFractions: [(CGFloat, CGFloat)] = [(1, 0), (0.62, 0.28), (0.34, 0.55)]
        let head = length * 0.16
        let controls = zip(authored, dashFractions).map { width, dash in
            StreakStroke(width: width * scale * growth, dash: head * dash.0, phase: head * dash.1)
        }
        guard growth > 1, let first = controls.first, let last = controls.last else { return controls }
        // A point is the largest step that still reads as one edge. The head-to-middle drop is the steep one.
        let maxStep: CGFloat = 1
        let widest = zip(controls, controls.dropFirst()).map { $0.width - $1.width }.max() ?? 0
        let perSegment = max(1, Int((widest / maxStep).rounded(.up)))
        let count = perSegment * (controls.count - 1) + 1
        guard count > controls.count else { return controls }
        return (0..<count).map { index in
            if index == 0 { return first }
            if index == count - 1 { return last }
            return blend(controls, CGFloat(index) / CGFloat(count - 1))
        }
    }

    private func blend(_ controls: [StreakStroke], _ t: CGFloat) -> StreakStroke {
        let scaled = min(CGFloat(controls.count - 1), max(0, t * CGFloat(controls.count - 1)))
        let lower = min(controls.count - 2, Int(scaled))
        let local = scaled - CGFloat(lower)
        let start = controls[lower]
        let end = controls[lower + 1]
        return StreakStroke(
            width: start.width + (end.width - start.width) * local,
            dash: start.dash + (end.dash - start.dash) * local,
            phase: start.phase + (end.phase - start.phase) * local)
    }

    private func syncStreakLayers(_ count: Int) {
        while streaks.count < count {
            let shape = CAShapeLayer()
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.shadowOpacity = 0
            shape.shadowRadius = 0
            shape.opacity = 0
            if let template = streaks.first {
                shape.path = template.path
                shape.bounds = template.bounds
                shape.position = template.position
                shape.contentsScale = template.contentsScale
            }
            streakHost.addSublayer(shape)
            streaks.append(shape)
        }
        while streaks.count > count {
            let extra = streaks.removeLast()
            extra.removeAllAnimations()
            extra.removeFromSuperlayer()
        }
    }

    private struct StreakStroke {
        var width: CGFloat
        var dash: CGFloat
        var phase: CGFloat
    }

    private func stopStreak() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        streakHost.isHidden = true
        for shape in streaks {
            shape.removeAnimation(forKey: "dash")
            shape.opacity = 0
        }
        CATransaction.commit()
    }

    private func startLink() {
        guard link == nil, !holdingFill else { return }
        // The view's display link does not fire while the view is hidden or off any display.
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        // Each recording starts a link, so this reads the mode as it is now.
        link.preferredFrameRateRange = FloatingBarMotion.meterRate(
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        link.add(to: .main, forMode: .common)
        self.link = link
        meterActivity?.onWake = { [weak self] in
            guard let self, let link = self.link else { return }
            self.silence = SilencePause()
            link.isPaused = false
        }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        silence = SilencePause()
        flattenEdge()
    }

    /// The link keeps the view alive until `invalidate`. A link created before the view has a window
    /// is replaced once the view is on a display, so the callback follows that display.
    private func restoreMotion() {
        if case .listening = kind, warmingSince == nil, !holdingFill {
            stopLink()
            startLink()
        }
        if streakWanted { startStreak() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard case .listening = kind, warmingSince == nil, !holdingFill else {
            stopLink()
            return
        }
        sampleMeterFrame(at: link.timestamp)
    }

    func sampleMeterFrame(at time: TimeInterval) {
        guard let link, !link.isPaused else { return }
        setFillFromLevel(frame: time)
        if let meterActivity {
            // The capture gate's wake is independent of both display frames and the no-input cue.
            silence.update(gateOpen: meterActivity.gateOpen(), gateOpened: false, now: time)
            if silence.isPaused {
                // The last frame before the pause stays on screen, so it is flat.
                flattenEdge()
                link.isPaused = true
            }
        }
    }

    private static func holdsListeningFill(_ model: FloatingBarModel) -> Bool {
        if case .listening = model.kind, model.finalizingSince != nil { return true }
        return false
    }
}

/// The hourglass's colors (add-onboarding-shortcuts D6). Live: the matte gold two-stop fill and an ink-3 body with a
/// gold streak. Rehearsal, for motion that is not listening: a graphite fill and a `border` body with an
/// `on-graphite` streak (4.20:1 light, 4.84:1 dark, 6.26:1 and 3.17:1 with Increase Contrast, `rehearsal_streak_3`),
/// so gold keeps meaning only that Halo is listening.
struct HourglassPalette: Equatable {
    /// The listening and ready fill, top stop first.
    let fill: [ColorToken]
    /// The writing ribbon.
    let body: ColorToken
    /// The writing figure-eight.
    let streak: ColorToken

    static let live = HourglassPalette(
        fill: [HaloTokens.Color.markLight, HaloTokens.Color.markShadow], body: HaloTokens.Color.ink3,
        streak: HaloTokens.Color.markLight)
    static let rehearsal = HourglassPalette(
        fill: [HaloTokens.Color.graphite, HaloTokens.Color.graphite], body: HaloTokens.Color.border,
        streak: HaloTokens.Color.onGraphite)

    static func of(rehearsal: Bool) -> HourglassPalette { rehearsal ? .rehearsal : .live }

    /// The tint for a Reduce Motion still in rehearsal: the fill for listening and ready, the body for writing;
    /// nil keeps the still's own colors (live, paused, notices).
    func stillTint(for kind: FloatingBarKind) -> ColorToken? {
        guard self == .rehearsal else { return nil }
        switch kind {
        case .listening, .ready: return fill[0]
        case .writing: return body
        // The rehearsal bar never shows a meeting (add-meeting-capture D15).
        case .paused, .notice, .hidden, .meeting, .meetingNotice: return nil
        }
    }
}
