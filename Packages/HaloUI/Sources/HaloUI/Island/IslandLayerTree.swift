import AppKit
import CoreGraphics
import QuartzCore

/// Core Animation layer tree for the notch island hull and wing content (design.md 13.2).
@MainActor
public final class IslandLayerTree {
    public let root: CALayer
    public let hull: CAShapeLayer
    /// Mask applied to `contentRoot` (island minus housing).
    public let contentMaskLayer: CAShapeLayer
    public let contentRoot: CALayer
    public let leftWing: CALayer
    public let rightWing: CALayer
    public let meterHost: CALayer
    public let chamber: CALayer
    public let dot: CALayer
    public let timerText: CATextLayer
    public let figureText: CATextLayer
    public let destination: CALayer

    public init(size: CGSize) {
        root = CALayer()
        root.bounds = CGRect(origin: .zero, size: size)
        root.anchorPoint = CGPoint(x: 0.5, y: 0)
        root.isGeometryFlipped = true

        hull = CAShapeLayer()
        hull.fillColor = HaloTokens.Color.islandHull.nsColor.cgColor
        hull.strokeColor = nil
        hull.anchorPoint = CGPoint(x: 0.5, y: 0)
        hull.bounds = root.bounds
        hull.position = CGPoint(x: size.width / 2, y: 0)
        root.addSublayer(hull)

        contentRoot = CALayer()
        contentRoot.anchorPoint = CGPoint(x: 0.5, y: 0)
        contentRoot.bounds = root.bounds
        contentRoot.position = CGPoint(x: size.width / 2, y: 0)
        root.addSublayer(contentRoot)

        contentMaskLayer = CAShapeLayer()
        contentMaskLayer.fillColor = NSColor.white.cgColor
        contentMaskLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        contentMaskLayer.bounds = root.bounds
        contentMaskLayer.position = CGPoint(x: size.width / 2, y: 0)
        contentRoot.mask = contentMaskLayer

        leftWing = CALayer()
        rightWing = CALayer()
        meterHost = CALayer()
        chamber = CALayer()
        dot = CALayer()
        destination = CALayer()
        timerText = CATextLayer()
        figureText = CATextLayer()
        timerText.contentsScale = 2
        figureText.contentsScale = 2
        timerText.alignmentMode = .center
        figureText.alignmentMode = .center
        // No shadow on the neck (design.md 4.2).
        hull.shadowOpacity = 0

        contentRoot.addSublayer(leftWing)
        contentRoot.addSublayer(rightWing)
        leftWing.addSublayer(meterHost)
        leftWing.addSublayer(dot)
        rightWing.addSublayer(timerText)
        rightWing.addSublayer(figureText)
        rightWing.addSublayer(destination)
        meterHost.addSublayer(chamber)
    }

    /// Settled v1 pictures. Meeting and always-on pictures are not drawn (F1).
    public enum Picture: String, Sendable, CaseIterable {
        case rest
        case peek
        case peekClickOnly
        case warming
        case listening
        case noInput
        case paused
        case processing
        case processingReduceMotion
        case strike
        case fault
        case notice
        case dialRest
        case dialListening
    }

    /// Paints one settled picture. Gold is added only for listening, warming, processing and the Strike chamber.
    public func show(_ picture: Picture, geometry: NotchGeometry) {
        let shape = Self.shape(picture, geometry: geometry)
        let island = IslandPath.make(
            wL: shape.wL, wR: shape.wR, peek: shape.peek, bodyWidth: shape.bodyWidth,
            bodyHeight: shape.bodyHeight, geometry: geometry)
        apply(island: island)
        hull.isHidden = picture == .rest
        hull.opacity = picture == .rest ? 0 : 1
        clearContent()
        guard picture != .rest else { return }
        if picture == .peekClickOnly || picture == .dialRest || picture == .dialListening || picture == .notice {
            addPolish(size: root.bounds.size, picture: picture)
        }
        addWingContent(picture, geometry: geometry, bounds: island.bounds)
    }

    private struct Shape {
        var wL: CGFloat
        var wR: CGFloat
        var peek: CGFloat
        var bodyWidth: CGFloat
        var bodyHeight: CGFloat
    }

    private static func shape(_ picture: Picture, geometry: NotchGeometry) -> Shape {
        switch picture {
        case .rest:
            return Shape(wL: 0, wR: 0, peek: 0, bodyWidth: 0, bodyHeight: 0)
        case .peek, .peekClickOnly:
            return Shape(
                wL: HaloTokens.Island.peek, wR: HaloTokens.Island.peek, peek: geometry.peekDrop, bodyWidth: 0,
                bodyHeight: 0)
        case .warming, .listening, .noInput, .paused, .processing, .processingReduceMotion, .strike, .fault:
            return Shape(
                wL: HaloTokens.Island.wingCapturing, wR: HaloTokens.Island.wingCapturing, peek: 0, bodyWidth: 0,
                bodyHeight: 0)
        case .notice:
            return Shape(wL: 0, wR: 0, peek: 0, bodyWidth: 320, bodyHeight: BodyWidth.noticeHeight)
        case .dialRest:
            return Shape(wL: 0, wR: 0, peek: 0, bodyWidth: BodyWidth.dialNeed, bodyHeight: BodyWidth.dialHeightWithLast)
        case .dialListening:
            return Shape(
                wL: HaloTokens.Island.wingCapturing, wR: HaloTokens.Island.wingCapturing, peek: 0,
                bodyWidth: BodyWidth.dialNeed, bodyHeight: BodyWidth.dialHeightPlain)
        }
    }

    private func clearContent() {
        let extras = root.sublayers?.filter { $0 !== hull && $0 !== contentRoot } ?? []
        for layer in extras { layer.removeFromSuperlayer() }
        for layer in [leftWing, rightWing, meterHost, chamber, dot, destination, timerText, figureText] {
            let children = layer.sublayers ?? []
            for child in children { child.removeFromSuperlayer() }
            layer.backgroundColor = nil
            layer.isHidden = true
        }
    }

    private func addPolish(size: CGSize, picture: Picture) {
        guard picture == .peekClickOnly else { return }
        let line = CALayer()
        line.bounds = CGRect(x: 0, y: 0, width: max(1, size.width - 2), height: 1)
        line.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        line.position = CGPoint(x: size.width / 2, y: max(0, size.height - 1))
        line.backgroundColor = resolved(HaloTokens.Color.rule)
        root.addSublayer(line)
    }

    private func addWingContent(_ picture: Picture, geometry: NotchGeometry, bounds: CGRect) {
        let originX = -bounds.minX
        let wing = HaloTokens.Island.wingCapturing
        let left = CGPoint(
            x: originX + IslandLayout.wingCenterX(wing: wing, n: geometry.n, leading: true), y: geometry.h / 2)
        let right = CGPoint(
            x: originX + IslandLayout.wingCenterX(wing: wing, n: geometry.n, leading: false), y: geometry.h / 2)
        let ink2 = HaloTokens.Color.ink2.nsColor
        switch picture {
        case .warming, .listening, .dialListening:
            placeMark(center: left, gold: true, processing: false)
            placeSwatch(center: right, color: ink2, size: CGSize(width: 10, height: 10))
        case .noInput:
            placeMark(center: left, gold: true, processing: false)
            placeSwatch(center: right, color: ink2, size: CGSize(width: 10, height: 10))
        case .processing:
            placeMark(center: left, gold: true, processing: true)
            placeChamber()
            placeSwatch(center: right, color: ink2, size: CGSize(width: 22, height: 8))
        case .processingReduceMotion:
            placeMark(center: left, gold: true, processing: false)
            placeSwatch(center: right, color: HaloTokens.Color.ink.nsColor, size: CGSize(width: 28, height: 8))
        case .paused:
            placeMark(center: left, gold: false, processing: false)
            placeSwatch(
                center: CGPoint(x: left.x + 8, y: geometry.h * 0.75), color: ink2, size: CGSize(width: 6, height: 6))
        case .fault:
            placeMark(center: left, gold: false, processing: false)
            placeSwatch(
                center: CGPoint(x: left.x + 8, y: geometry.h * 0.75), color: HaloTokens.Color.warning.nsColor,
                size: CGSize(width: 6, height: 6))
        case .strike:
            placeMark(center: left, gold: true, processing: false)
            placeChamber()
            placeSwatch(center: right, color: ink2, size: CGSize(width: 28, height: 8))
        case .rest, .peek, .peekClickOnly, .notice, .dialRest:
            break
        }
    }

    private func placeMark(center: CGPoint, gold: Bool, processing: Bool) {
        meterHost.removeFromSuperlayer()
        root.addSublayer(meterHost)
        meterHost.isHidden = false
        meterHost.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        meterHost.bounds = CGRect(x: 0, y: 0, width: 14, height: 16)
        meterHost.position = center
        meterHost.contents = nil
        let opacity = processing ? HaloTokens.Island.processingRibbonMarkLight : 1
        let color = gold ? HaloTokens.Color.markLight : HaloTokens.Color.ink3
        meterHost.backgroundColor = resolved(color, alpha: opacity)
        meterHost.cornerRadius = 3
    }

    private func placeChamber() {
        chamber.removeFromSuperlayer()
        meterHost.addSublayer(chamber)
        chamber.isHidden = false
        chamber.bounds = CGRect(x: 0, y: 0, width: 10, height: 6)
        chamber.position = CGPoint(x: meterHost.bounds.midX, y: meterHost.bounds.midY + 2)
        chamber.backgroundColor = resolved(HaloTokens.Color.markLight)
    }

    private func placeSwatch(center: CGPoint, color: NSColor, size: CGSize) {
        let swatch = CALayer()
        swatch.bounds = CGRect(origin: .zero, size: size)
        swatch.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        swatch.position = center
        swatch.backgroundColor = resolvedColor(color)
        root.addSublayer(swatch)
    }

    private func resolved(_ token: ColorToken, alpha: CGFloat = 1) -> CGColor {
        resolvedColor(token.nsColor.withAlphaComponent(alpha))
    }

    private func resolvedColor(_ color: NSColor) -> CGColor {
        var baked = color
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            baked = color.usingColorSpace(.sRGB) ?? color
        }
        return baked.cgColor
    }

    /// Live silhouette. `show(_:geometry:)` stays the snapshot path.
    public struct LiveShape: Equatable, Sendable {
        public var wing: CGFloat
        public var peek: CGFloat
        public var bodyWidth: CGFloat
        public var bodyHeight: CGFloat

        public init(wing: CGFloat, peek: CGFloat, bodyWidth: CGFloat, bodyHeight: CGFloat) {
            self.wing = wing
            self.peek = peek
            self.bodyWidth = bodyWidth
            self.bodyHeight = bodyHeight
        }

        public static let hidden = LiveShape(wing: 0, peek: 0, bodyWidth: 0, bodyHeight: 0)
    }

    private var shownShape = LiveShape.hidden

    /// Paints the live island. Reduce Motion sets the final path with a short fade and no travel.
    public func showLive(
        _ picture: Picture, geometry: NotchGeometry, shape: LiveShape, spring: IslandSpring?,
        reduceMotion: Bool
    ) {
        let island = IslandPath.make(
            wL: shape.wing, wR: shape.wing, peek: shape.peek, bodyWidth: shape.bodyWidth,
            bodyHeight: shape.bodyHeight, geometry: geometry)
        if reduceMotion || spring == nil || shape == shownShape {
            hull.removeAnimation(forKey: "shape")
            contentMaskLayer.removeAnimation(forKey: "shape")
            apply(island: island)
            if reduceMotion, shape != shownShape {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.0
                fade.toValue = 1.0
                fade.duration = HaloTokens.Motion.reduceMotionFade
                root.add(fade, forKey: "fade")
            }
        } else if let spring {
            animate(from: shownShape, to: shape, spring: spring, geometry: geometry, final: island)
        }
        shownShape = shape
        hull.isHidden = picture == .rest && shape.wing == 0 && shape.peek == 0 && shape.bodyHeight == 0
        hull.opacity = hull.isHidden ? 0 : 1
        clearContent()
        guard !hull.isHidden else { return }
        if picture == .peekClickOnly {
            addPolish(size: root.bounds.size, picture: picture)
        }
        addWingContent(picture, geometry: geometry, bounds: island.bounds)
    }

    /// Ribbon image for the live meter. Skips implicit actions (design.md 12.3).
    public func setMeter(low: CGFloat, high: CGFloat) {
        guard let image = MeterRibbon.image(low: low, high: high) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        meterHost.contents = image
        meterHost.backgroundColor = nil
        meterHost.contentsGravity = .resize
        CATransaction.commit()
    }

    /// Ink-2 timer or struck figure. Latency text stays ink-2.
    public func setCaption(timer: String?, figure: NSAttributedString?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let timer {
            timerText.isHidden = false
            timerText.string = timer
            timerText.foregroundColor = resolved(HaloTokens.Color.ink2)
            timerText.fontSize = 11
            timerText.bounds = CGRect(x: 0, y: 0, width: 44, height: 14)
        }
        if let figure {
            figureText.isHidden = false
            figureText.string = figure
            figureText.foregroundColor = resolved(HaloTokens.Color.ink2)
            figureText.bounds = CGRect(x: 0, y: 0, width: 48, height: 14)
        }
        CATransaction.commit()
    }

    private func animate(
        from: LiveShape, to: LiveShape, spring: IslandSpring, geometry: NotchGeometry, final: IslandPath
    ) {
        let times = KeyframeSampler.sampleTimes(spring: spring, framesPerSecond: 120)
        let samples = times.map {
            IslandMovement.solve(spring: spring, from: 0, to: 1, initialVelocity: 0, time: $0).value
        }
        var hulls: [CGPath] = []
        var masks: [CGPath] = []
        for sample in samples {
            let t = CGFloat(sample)
            let island = IslandPath.make(
                wL: lerp(from.wing, to.wing, t), wR: lerp(from.wing, to.wing, t),
                peek: lerp(from.peek, to.peek, t), bodyWidth: lerp(from.bodyWidth, to.bodyWidth, t),
                bodyHeight: lerp(from.bodyHeight, to.bodyHeight, t), geometry: geometry)
            var shift = CGAffineTransform(translationX: -island.bounds.minX, y: -island.bounds.minY)
            hulls.append(island.path.copy(using: &shift) ?? island.path)
            masks.append(island.contentMask.copy(using: &shift) ?? island.contentMask)
        }
        let hullAnimation = KeyframeSampler.pathAnimation(keyPath: "path", times: times, paths: hulls)
        let maskAnimation = KeyframeSampler.pathAnimation(keyPath: "path", times: times, paths: masks)
        hull.add(hullAnimation, forKey: "shape")
        contentMaskLayer.add(maskAnimation, forKey: "shape")
        apply(island: final)
    }

    private func lerp(_ from: CGFloat, _ to: CGFloat, _ t: CGFloat) -> CGFloat {
        from + (to - from) * t
    }

    /// Applies a settled island silhouette to the hull and content mask. The path is centred on x = 0, so it is
    /// moved by the bounds' origin into the layers' own space, as every animation keyframe is.
    public func apply(island: IslandPath) {
        var shift = CGAffineTransform(translationX: -island.bounds.minX, y: -island.bounds.minY)
        hull.path = island.path.copy(using: &shift) ?? island.path
        contentMaskLayer.path = island.contentMask.copy(using: &shift) ?? island.contentMask
        let size = CGSize(width: max(island.bounds.width, 1), height: max(island.bounds.height, 1))
        root.bounds = CGRect(origin: .zero, size: size)
        for layer in [hull, contentRoot, contentMaskLayer] {
            layer.bounds = root.bounds
            layer.position = CGPoint(x: size.width / 2, y: 0)
        }
    }
}

/// Offscreen render helpers for island snapshot tests (design.md 4.1 mask proof).
public enum IslandRender {
    /// Renders `layer` into a bitmap. Returns nil when the context cannot be created.
    public static func render(
        _ layer: CALayer, size: CGSize, scale: CGFloat = 2
    ) -> CGImage? {
        let width = max(1, Int(size.width * scale))
        let height = max(1, Int(size.height * scale))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        var image: CGImage?
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            layer.render(in: context)
            image = context.makeImage()
        }
        return image
    }

    /// True when every sample outside `mask` in `image` has alpha under `alphaCeiling`.
    public static func pixelsOutsideMaskAreEmpty(
        image: CGImage, mask: CGPath, scale: CGFloat = 2, alphaCeiling: UInt8 = 8
    ) -> Bool {
        guard let data = image.dataProvider?.data as Data? else { return false }
        let width = image.width
        let height = image.height
        let bytesPerRow = image.bytesPerRow
        return data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let point = CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)
                    if !mask.contains(point, using: .evenOdd) {
                        let offset = y * bytesPerRow + x * 4
                        let alpha = base[offset + 3]
                        if alpha > alphaCeiling { return false }
                    }
                    x += 4
                }
                y += 4
            }
            return true
        }
    }
}
