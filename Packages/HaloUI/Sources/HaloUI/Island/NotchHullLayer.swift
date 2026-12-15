import AppKit
import QuartzCore

/// The island's hull on Core Animation (improve-notch-island D5, D9): one black `CAShapeLayer` in a plain
/// sublayer that fills the panel, and the content mask built by the same call. Every path comes from
/// `SilhouettePath.make` through one transform, `translate(Pw/2, 0)`, which the hit test, the overlay and the
/// snapshots use too, so no second path can disagree with the drawn one.
///
/// `root` goes into the panel's flipped content view (y down from the screen's top edge); its backing layer is
/// never flipped by hand. `mask` is the content `NSHostingView`'s layer mask.
@MainActor
public final class NotchHullLayer {
    /// Fills the panel; holds the shadow, the hull and the strokes.
    public let root = CALayer()
    public let hull = CAShapeLayer()
    /// The content's mask: the same path as the hull.
    public let mask = CAShapeLayer()
    /// The static popover shadow below T, shown once an expanded shape settles.
    public let shadow = CAShapeLayer()
    /// Increase Contrast: a 1 pt `border-hc` keyline along the outline below T.
    public let keyline = CAShapeLayer()
    /// Aware's (and the compact hover acknowledgement's) 1 pt `border` lower edge when T = H (D10).
    public let lowerEdge = CAShapeLayer()
    /// The toast cue (add-app-notification-toasts D9): a neutral ink-3 stroke along the outline below the housing,
    /// shown once when a toast posts while the notch draws a shape. It follows the hull's path and never changes
    /// the path, the content mask or the hit area; one Core Animation pass clears it, with no timer.
    public let cue = CAShapeLayer()

    public private(set) var metrics: NotchMetrics
    public private(set) var panelSize: CGSize
    /// The shape the hull is at or moving to.
    public var target: NotchShape { movement.target }
    private var movement: NotchShapeMovement
    private let keylineClip = CAShapeLayer()
    private var highStroke = NSColor.black.cgColor
    private var plainStroke = NSColor.black.cgColor
    private let edgeClip = CAShapeLayer()
    private let cueClip = CAShapeLayer()
    private var cueStroke = NSColor.black.cgColor
    private var cueHighStroke = NSColor.black.cgColor

    /// The cue's hold between its fade in (`quick`) and fade out (`unfold`).
    public static let cueHold: TimeInterval = 0.6
    public static var cueDuration: TimeInterval { HaloTokens.Motion.quick + cueHold + HaloTokens.Motion.unfold }
    public static let cueAnimationKey = "toastCue"

    public init(metrics: NotchMetrics, panelSize: CGSize? = nil, at time: TimeInterval = CACurrentMediaTime()) {
        self.metrics = metrics
        self.panelSize = panelSize ?? IslandPanelSpec.panelSize(metrics: metrics)
        movement = NotchShapeMovement(at: NotchLayout.target(.rest, metrics: metrics), time: time)
        build()
        layout()
    }

    /// The one transform from shape-local coordinates (origin on the notch axis at the screen's top, y down)
    /// to the panel: `translate(Pw/2, 0)`.
    public nonisolated static func transform(metrics: NotchMetrics, panelSize: CGSize) -> CGAffineTransform {
        CGAffineTransform(translationX: panelSize.width / 2, y: 0)
    }

    /// The silhouette for `shape` in panel coordinates.
    public nonisolated static func path(_ shape: NotchShape, metrics: NotchMetrics, panelSize: CGSize) -> CGPath {
        let local = SilhouettePath.make(shape, metrics: metrics)
        var transform = transform(metrics: metrics, panelSize: panelSize)
        return local.copy(using: &transform) ?? local
    }

    /// New metrics (screen parameters, wake, Space): resizes the layers and jumps to the current target.
    public func update(metrics: NotchMetrics, panelSize: CGSize? = nil, at time: TimeInterval = CACurrentMediaTime()) {
        self.metrics = metrics
        self.panelSize = panelSize ?? IslandPanelSpec.panelSize(metrics: metrics)
        layout()
        jump(to: movement.target, at: time)
    }

    /// Moves the hull to `target` on `spring` from its current shape and velocity (D9). The model paths are set
    /// to the target first, then a keyframe animation that ends on that same value is added, so nothing jumps
    /// when it is removed. A nil spring sets the target at once; with `crossFade` (Reduce Motion) the settled
    /// target fades in over `wind` and nothing travels or grows (report 17 §6.2).
    ///
    /// With `edgeFollowsSwell` (the membrane under Increase Contrast, add-notch-membrane M11) the lower edge's opacity
    /// is min(1, s / edgeFull) of the drawn swell, as a keyframe track sampled from the same spring samples as the
    /// path, so the edge and the bulge always move together; otherwise the edge is fully opaque.
    @discardableResult public func apply(
        _ target: NotchShape, spring: IslandSpring?, crossFade: Bool = false, edgeFollowsSwell: Bool = false,
        at time: TimeInterval = CACurrentMediaTime()
    ) -> NotchKeyframes? {
        guard let spring else {
            if crossFade, target != movement.target { addCrossFade() }
            jump(to: target, at: time)
            setEdgeOpacity(edgeFollowsSwell ? NotchMembrane.edgeOpacity(swell: target.swell) : 1, track: nil)
            return nil
        }
        movement.retarget(to: target, spring: spring, at: time)
        let keyframes = KeyframeSampler.sampleTransition(movement, metrics: metrics)
        var transform = Self.transform(metrics: metrics, panelSize: panelSize)
        let paths = keyframes.paths.map { $0.copy(using: &transform) ?? $0 }
        let final = Self.path(target, metrics: metrics, panelSize: panelSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hideShadow()
        for layer in shapedLayers {
            layer.removeAnimation(forKey: "path")
            layer.path = final
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.calculationMode = .linear
            animation.values = paths
            animation.keyTimes = Self.keyTimes(keyframes.times)
            animation.duration = keyframes.duration
            layer.add(animation, forKey: "path")
        }
        setEdgeOpacity(
            edgeFollowsSwell ? NotchMembrane.edgeOpacity(swell: target.swell) : 1,
            track: edgeFollowsSwell ? keyframes : nil)
        CATransaction.commit()
        return keyframes
    }

    /// The key of the lower edge's opacity track (add-notch-membrane M11).
    public static let edgeOpacityKey = "membraneEdge"

    /// Sets the lower edge's model opacity and, with `track`, the keyframe track that ends on it.
    private func setEdgeOpacity(_ final: CGFloat, track: NotchKeyframes?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lowerEdge.removeAnimation(forKey: Self.edgeOpacityKey)
        lowerEdge.opacity = Float(final)
        if let track, track.duration > 0 {
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.calculationMode = .linear
            animation.values = track.edgeOpacities.map { Double($0) }
            animation.keyTimes = Self.keyTimes(track.times)
            animation.duration = track.duration
            lowerEdge.add(animation, forKey: Self.edgeOpacityKey)
        }
        CATransaction.commit()
    }

    /// Called when the transition has settled: an expanded shape's static shadow below T fades in over `quick`.
    public func settle() {
        let shape = movement.target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shape.d > metrics.t + 1 {
            let below = CGRect(x: 0, y: metrics.t, width: panelSize.width, height: panelSize.height)
            shadow.shadowPath = Self.path(shape, metrics: metrics, panelSize: panelSize).intersection(
                CGPath(rect: below, transform: nil))
            shadow.isHidden = false
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = HaloTokens.Motion.quick
            shadow.add(fade, forKey: "fade")
        } else {
            hideShadow()
        }
        CATransaction.commit()
    }

    /// Increase Contrast's keyline (D10, report 17 §6.1).
    public func setIncreaseContrast(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        keyline.isHidden = !on
        CATransaction.commit()
    }

    /// The 1 pt lower edge (D10, report 17 §6.1, §6.2): Aware when T = H, where its lower edge would otherwise
    /// sit on black, and on every background under Increase Contrast; the compact hover acknowledgement under
    /// Reduce Motion. `border`, or `border-hc` under Increase Contrast.
    public func setLowerEdge(_ on: Bool, highContrast: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lowerEdge.isHidden = !on
        lowerEdge.strokeColor = highContrast ? highStroke : plainStroke
        CATransaction.commit()
    }

    /// Plays the toast cue once: the stroke fades in over `quick`, holds, and fades out over `unfold`. Only opacity
    /// changes, so Reduce Motion keeps it. A new cue restarts from zero. The model opacity stays 0, so the cue is
    /// gone when the animation ends or is removed.
    public func playCue(highContrast: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cue.removeAnimation(forKey: Self.cueAnimationKey)
        cue.strokeColor = highContrast ? cueHighStroke : cueStroke
        cue.opacity = 0
        let total = Self.cueDuration
        let fadeIn = HaloTokens.Motion.quick / total
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [0, 1, 1, 0]
        animation.keyTimes = [0, fadeIn, fadeIn + Self.cueHold / total, 1].map { NSNumber(value: $0) }
        animation.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .easeIn),
        ]
        animation.duration = total
        cue.add(animation, forKey: Self.cueAnimationKey)
        CATransaction.commit()
    }

    /// Snapshot fixtures: the cue's held frame, without animation.
    public func showCueStill(highContrast: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cue.removeAnimation(forKey: Self.cueAnimationKey)
        cue.strokeColor = highContrast ? cueHighStroke : cueStroke
        cue.opacity = 1
        CATransaction.commit()
    }

    // MARK: Building

    private var shapedLayers: [CAShapeLayer] { [hull, mask, keyline, lowerEdge, cue] }

    private func build() {
        root.masksToBounds = false
        hull.fillColor = HaloTokens.Color.islandHull.nsColor.cgColor
        hull.strokeColor = nil
        hull.shadowOpacity = 0
        mask.fillColor = NSColor.black.cgColor
        shadow.fillColor = nil
        shadow.shadowColor = NSColor.black.cgColor
        shadow.shadowOpacity = 0.3
        shadow.shadowRadius = 12
        shadow.shadowOffset = CGSize(width: 0, height: 6)
        shadow.isHidden = true
        keyline.fillColor = nil
        keyline.lineWidth = 1
        keyline.isHidden = true
        keyline.mask = keylineClip
        keylineClip.fillColor = NSColor.black.cgColor
        lowerEdge.fillColor = nil
        lowerEdge.lineWidth = 1
        lowerEdge.isHidden = true
        lowerEdge.mask = edgeClip
        edgeClip.fillColor = NSColor.black.cgColor
        // 2 pt centred on the outline: 1 pt on the hull's edge and 1 pt outside it, below the housing only.
        cue.fillColor = nil
        cue.lineWidth = 2
        cue.opacity = 0
        cue.mask = cueClip
        cueClip.fillColor = NSColor.black.cgColor
        applyStrokeColors()
        root.addSublayer(shadow)
        root.addSublayer(hull)
        root.addSublayer(keyline)
        root.addSublayer(lowerEdge)
        root.addSublayer(cue)
    }

    private func applyStrokeColors() {
        let dark = NSAppearance(named: .darkAqua)
        var high = NSColor.black.cgColor
        var plain = NSColor.black.cgColor
        var cuePlain = NSColor.black.cgColor
        var cueHigh = NSColor.black.cgColor
        dark?.performAsCurrentDrawingAppearance {
            high = HaloTokens.Color.border.highContrast.nsColor.cgColor
            plain = HaloTokens.Color.border.nsColor.cgColor
            cuePlain = HaloTokens.Color.ink3.nsColor.cgColor
            cueHigh = HaloTokens.Color.ink2.nsColor.cgColor
        }
        cueStroke = cuePlain
        cueHighStroke = cueHigh
        cue.strokeColor = cuePlain
        highStroke = high
        plainStroke = plain
        keyline.strokeColor = high
        lowerEdge.strokeColor = plain
    }

    private func layout() {
        let bounds = CGRect(origin: .zero, size: panelSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [root, shadow, hull, mask, keyline, lowerEdge, cue, keylineClip, edgeClip, cueClip] {
            layer.bounds = bounds
            layer.anchorPoint = .zero
            layer.position = .zero
            layer.contentsScale = metrics.scale
        }
        // The keyline draws only below T; the lower edge only below the housing (nothing inside it).
        keylineClip.path = CGPath(
            rect: CGRect(x: 0, y: metrics.t, width: panelSize.width, height: panelSize.height), transform: nil)
        edgeClip.path = CGPath(
            rect: CGRect(x: 0, y: metrics.h, width: panelSize.width, height: panelSize.height), transform: nil)
        cueClip.path = edgeClip.path
        CATransaction.commit()
    }

    private func jump(to target: NotchShape, at time: TimeInterval) {
        movement = NotchShapeMovement(at: target, time: time)
        let path = Self.path(target, metrics: metrics, panelSize: panelSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in shapedLayers {
            layer.removeAnimation(forKey: "path")
            layer.path = path
        }
        CATransaction.commit()
    }

    /// Reduce Motion's form of a shape change: the hull, its strokes and the content mask cross-fade from what
    /// is drawn to the new path over `wind`.
    private func addCrossFade() {
        for layer in [root, mask] as [CALayer] {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = HaloTokens.Motion.wind
            layer.add(fade, forKey: "crossFade")
        }
    }

    private func hideShadow() {
        shadow.isHidden = true
        shadow.shadowPath = nil
    }

    private static func keyTimes(_ times: [Double]) -> [NSNumber] {
        guard let last = times.last, last > 0 else { return times.map { _ in NSNumber(value: 0) } }
        return times.map { NSNumber(value: $0 / last) }
    }
}
