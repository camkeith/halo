import AppKit
import Metal
import QuartzCore
import SwiftUI
import Testing

@testable import Halo

/// Renders a view that was never ordered in with `CARenderer` into a Metal texture and reads it back
/// (improve-notch-island D22), so a test sees what Core Animation composites, masks included.
@MainActor enum CARenderedView {
    struct NoMetalDevice: Error, CustomStringConvertible {
        var description: String { "no Metal device" }
    }

    struct RenderFailed: Error, CustomStringConvertible {
        var description: String
    }

    /// BGRA pixels, rows top to bottom as the view appears, `scale` device pixels per point.
    struct Bitmap {
        var width: Int
        var height: Int
        var scale: CGFloat
        var bytes: [UInt8]

        func alpha(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }
        func red(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 2] }
        func green(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 1] }
        func blue(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4] }

        /// Opaque enough to count as drawn.
        func drawn(x: Int, y: Int) -> Bool { alpha(x: x, y: y) > 127 }

        /// The drawn runs' ends on row `y`: the first and last drawn column, or nil for an empty row.
        func run(y: Int) -> (first: Int, last: Int)? {
            guard let first = (0..<width).first(where: { drawn(x: $0, y: y) }),
                let last = (0..<width).last(where: { drawn(x: $0, y: y) })
            else { return nil }
            return (first, last)
        }
    }

    /// A borderless window that is never ordered in. AppKit attaches a layer-backed view's subview layers only once
    /// the view is in a window; keep the window alive while rendering.
    static func offscreenWindow(for view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: view.frame.size), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    /// Lays the view out, displays it and renders its layer tree once. `prepare: false` renders the tree exactly as
    /// the last transaction committed it; `time` renders running animations at that media time.
    static func render(
        _ view: NSView, scale: CGFloat = 2, prepare: Bool = true, time: CFTimeInterval = CACurrentMediaTime()
    ) throws -> Bitmap {
        guard let device = MTLCreateSystemDefaultDevice() else { throw NoMetalDevice() }
        if prepare {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            CATransaction.flush()
        }
        guard let layer = view.layer else { throw RenderFailed(description: "the view has no layer") }
        let width = Int((view.bounds.width * scale).rounded())
        let height = Int((view.bounds.height * scale).rounded())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .managed
        guard let texture = device.makeTexture(descriptor: descriptor), let queue = device.makeCommandQueue() else {
            throw RenderFailed(description: "no texture or command queue")
        }
        // A scaling root, so one point is `scale` device pixels; the view's layer is borrowed for the render.
        let root = CALayer()
        root.anchorPoint = .zero
        root.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        root.position = .zero
        root.sublayerTransform = CATransform3DMakeScale(scale, scale, 1)
        let superlayer = layer.superlayer
        root.addSublayer(layer)
        // The borrowed tree must be committed before the renderer sees it.
        CATransaction.flush()
        defer {
            layer.removeFromSuperlayer()
            superlayer?.addSublayer(layer)
        }
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        renderer.layer = root
        renderer.bounds = root.bounds
        CATransaction.flush()
        renderer.beginFrame(atTime: time, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        guard let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else {
            throw RenderFailed(description: "no blit encoder")
        }
        blit.synchronize(resource: texture)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&raw, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // Core Animation draws y up, so the texture's first row is the view's bottom: reverse to top down.
        var bytes = [UInt8](repeating: 0, count: raw.count)
        let row = width * 4
        for y in 0..<height {
            bytes.replaceSubrange(y * row..<(y + 1) * row, with: raw[(height - 1 - y) * row..<(height - y) * row])
        }
        return Bitmap(width: width, height: height, scale: scale, bytes: bytes)
    }
}

/// The proof the live-path tests stand on (D22): a SwiftUI fill masked by a `CAShapeLayer` renders only inside the
/// mask. Not behind the capture-skip flag; a Mac without Metal fails it.
@MainActor @Suite struct CARendererProofTests {
    @Test func maskedHostingViewRendersOnlyInsideTheMask() throws {
        let size = CGSize(width: 100, height: 60)
        let host = NSHostingView(rootView: Color.red.ignoresSafeArea())
        host.frame = CGRect(origin: .zero, size: size)
        host.wantsLayer = true
        let mask = CAShapeLayer()
        mask.frame = host.bounds
        // 40 x 20 pt, in the view's top-left quarter as it appears on screen.
        let rect = CGRect(x: 10, y: 8, width: 40, height: 20)
        let layerRect = host.isFlipped ? rect : CGRect(x: rect.minX, y: size.height - rect.maxY, width: 40, height: 20)
        mask.path = CGPath(rect: layerRect, transform: nil)
        host.layer?.mask = mask

        let bitmap = try CARenderedView.render(host)
        let scale = Int(bitmap.scale)
        func inside(_ x: CGFloat, _ y: CGFloat) -> Bool {
            bitmap.drawn(x: Int(x) * scale, y: Int(y) * scale)
        }
        // Inside: the fill.
        for (x, y) in [(12.0, 10.0), (30.0, 18.0), (48.0, 26.0)] {
            #expect(inside(x, y), "no fill at \(x), \(y)")
            #expect(bitmap.red(x: Int(x) * scale, y: Int(y) * scale) > 200)
        }
        // Outside: clear.
        for (x, y) in [(5.0, 5.0), (60.0, 18.0), (30.0, 40.0), (95.0, 55.0)] {
            #expect(!inside(x, y), "content outside the mask at \(x), \(y)")
        }
        let drawnPixels = (0..<bitmap.height).reduce(0) { total, y in
            total + (0..<bitmap.width).filter { bitmap.drawn(x: $0, y: y) }.count
        }
        #expect(drawnPixels == 40 * 20 * scale * scale)
    }
}
