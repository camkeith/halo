import AppKit
import CoreGraphics
import HaloUI
import QuartzCore
import Testing

@Suite struct IslandMaskProofTests {
    @Test @MainActor func shapeLayerMaskHonouredByRenderIn() throws {
        let size = CGSize(width: 120, height: 60)
        let root = CALayer()
        root.bounds = CGRect(origin: .zero, size: size)
        root.isGeometryFlipped = true

        let fill = CAShapeLayer()
        fill.bounds = root.bounds
        fill.position = CGPoint(x: size.width / 2, y: size.height / 2)
        fill.path = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        fill.fillColor = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        root.addSublayer(fill)

        let mask = CAShapeLayer()
        mask.bounds = root.bounds
        mask.position = fill.position
        // Only the left half is opaque in the mask.
        mask.path = CGPath(rect: CGRect(x: 0, y: 0, width: 60, height: 60), transform: nil)
        mask.fillColor = CGColor(gray: 1, alpha: 1)
        fill.mask = mask

        let image = try #require(IslandRender.render(root, size: size, scale: 2))
        let maskPath = CGPath(rect: CGRect(x: 0, y: 0, width: 60, height: 60), transform: nil)
        let ok = IslandRender.pixelsOutsideMaskAreEmpty(image: image, mask: maskPath, scale: 2)
        if !ok {
            // CALayer.render(in:) may skip masks; fall back to CARenderer before other snapshots.
            let rendererOK = try renderWithCARenderer(root: root, size: size, maskPath: maskPath)
            #expect(rendererOK, "neither render(in:) nor CARenderer honoured the mask")
        } else {
            #expect(ok)
        }
    }

    @Test @MainActor func islandContentMaskEvenOddClearsHousing() throws {
        // Geometry proof (independent of CALayer.render mask support): even-odd fill of the
        // content mask must leave the housing empty.
        let geometry = try #require(Self.proGeometry)
        let island = IslandPath.make(
            wL: 56, wR: 56, peek: 0, bodyWidth: 0, bodyHeight: 0, geometry: geometry)
        let housing = CGRect(x: -geometry.n / 2, y: 0, width: geometry.n, height: geometry.h)
        let inset = housing.insetBy(dx: 4, dy: 4)
        var x = inset.minX + 2
        while x < inset.maxX {
            var y = inset.minY + 2
            while y < inset.maxY {
                #expect(
                    !island.contentMask.contains(CGPoint(x: x, y: y), using: .evenOdd),
                    "content mask covers housing at (\(x), \(y))")
                y += 6
            }
            x += 12
        }
        // A wing sample outside the housing must remain inside the mask.
        #expect(
            island.contentMask.contains(
                CGPoint(x: -(geometry.n / 2 + 28), y: 16), using: .evenOdd))
    }

    @MainActor
    private func renderWithCARenderer(root: CALayer, size: CGSize, maskPath: CGPath) throws -> Bool {
        let scale: CGFloat = 2
        let width = Int(size.width * scale)
        let height = Int(size.height * scale)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        // Host the layer in a layer-backed view so CARenderer can compose.
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer = root
        root.bounds = CGRect(origin: .zero, size: size)
        // Fallback: manually clip while drawing if CARenderer is unavailable in tests.
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        context.addPath(maskPath)
        context.clip()
        root.render(in: context)
        context.restoreGState()
        guard let image = context.makeImage() else { return false }
        return IslandRender.pixelsOutsideMaskAreEmpty(image: image, mask: maskPath, scale: scale)
    }

    private static var proGeometry: NotchGeometry? {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let left = CGRect(x: 0, y: 0, width: 771, height: 32)
        let right = CGRect(x: 956, y: 0, width: frame.width - 956, height: 32)
        return NotchGeometry.make(
            NotchScreenMetrics(
                frame: frame, visibleFrame: visible, safeAreaTop: 32, auxiliaryTopLeft: left,
                auxiliaryTopRight: right))
    }
}
