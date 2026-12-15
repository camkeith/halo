#if DEBUG
    import AppKit
    import HaloUI
    import QuartzCore

    /// The Debug axis check (improve-notch-island D5, task 8.7): under `-HaloNotchOverlay YES` the panel draws a 1 pt
    /// magenta stroke on the predicted housing and a 1 pt cyan stroke 1 pt outside the target silhouette, and the
    /// panel can be captured (`sharingType = .readOnly`), so a screenshot shows whether the hull sits on the camera.
    @MainActor final class NotchOverlay {
        private let housing = CAShapeLayer()
        private let outline = CAShapeLayer()

        init(in view: NSView) {
            for layer in [housing, outline] {
                layer.fillColor = nil
                layer.lineWidth = 1
                layer.zPosition = 10
                layer.actions = ["path": NSNull()]
                view.layer?.addSublayer(layer)
            }
            housing.strokeColor = NSColor.magenta.cgColor
            outline.strokeColor = NSColor.cyan.cgColor
        }

        /// Both strokes in the flipped panel's coordinates.
        func update(metrics: NotchMetrics, target: NotchShape) {
            let size = IslandPanelSpec.panelSize(metrics: metrics)
            var transform = NotchHullLayer.transform(metrics: metrics, panelSize: size)
            let box = CGRect(x: -metrics.n / 2, y: 0, width: metrics.n, height: metrics.h).insetBy(dx: 0.5, dy: 0.5)
            housing.path = CGPath(rect: box, transform: &transform)
            let shape = SilhouettePath.make(w: target.w, d: target.d, e: target.e, r: target.r, metrics: metrics)
            // Grown by 1 pt, then stroked on its edge: the line sits just outside the silhouette.
            let grown = shape.union(shape.copy(strokingWithWidth: 3, lineCap: .round, lineJoin: .round, miterLimit: 10))
            outline.path = grown.copy(using: &transform)
        }
    }
#endif
