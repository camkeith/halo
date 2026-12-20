#if DEBUG
    import AppKit
    import Metal
    import QuartzCore

    /// A disposable geometry spike. No labels, simulation, data access or production renderer dependency.
    @MainActor final class GraphRendererSpikeView: NSView {
        private struct Uniforms {
            var grid: SIMD2<UInt32>
            var radius: SIMD2<Float>
            var color: SIMD4<Float>
            var selectionColor: SIMD4<Float>
            var selected: UInt32
        }

        enum SetupError: Error { case metalUnavailable, missingShader }

        let scene: GraphRendererSpikeScene
        private let device: any MTLDevice
        private let queue: any MTLCommandQueue
        private let nodes: any MTLRenderPipelineState
        private let edges: any MTLRenderPipelineState
        private var displayLink: CADisplayLink?
        private var active = false
        private var dirty = true
        private var inFlight = false
        private var selected: Int?
        private(set) var submittedFrames = 0
        private(set) var completedFrames = 0
        var onPresented: (@MainActor (_ requested: CFTimeInterval, _ presented: CFTimeInterval) -> Void)?
        var isLinkRunning: Bool { displayLink != nil }

        init(scene: GraphRendererSpikeScene) throws {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                throw SetupError.metalUnavailable
            }
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            self.nodes = try Self.pipeline(
                device: device, library: library, vertex: "nodeVertex", fragment: "nodeColor")
            self.edges = try Self.pipeline(
                device: device, library: library, vertex: "edgeVertex", fragment: "edgeColor")
            self.device = device
            self.queue = queue
            self.scene = scene
            super.init(frame: .zero)
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { true }

        override func makeBackingLayer() -> CALayer {
            let layer = CAMetalLayer()
            layer.device = device
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            return layer
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
            stopLink()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification,
                    object: window)
            }
            invalidateFrame()
            reconcileLink()
        }

        override func viewDidHide() {
            super.viewDidHide()
            stopLink()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            visibilityChanged()
        }

        override func layout() {
            super.layout()
            invalidateFrame()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            invalidateFrame()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            invalidateFrame()
        }

        override func updateLayer() {
            drawFrame()
        }

        override func mouseDown(with event: NSEvent) {
            select(event)
            setActive(true)
        }

        override func mouseDragged(with event: NSEvent) { select(event) }
        override func mouseUp(with event: NSEvent) { setActive(false) }

        func setActive(_ active: Bool) {
            self.active = active
            reconcileLink()
        }

        private func select(_ event: NSEvent) {
            selected = scene.hit(at: convert(event.locationInWindow, from: nil), in: bounds.size)
            invalidateFrame()
        }

        private var activity: GraphRendererSpikeActivity {
            GraphRendererSpikeActivity(
                visible: window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
                    && bounds.width > 0 && bounds.height > 0,
                active: active, dirty: dirty)
        }

        private func invalidateFrame() {
            dirty = true
            needsDisplay = true
        }

        @objc private func visibilityChanged() {
            reconcileLink()
            if activity.wantsFrame { invalidateFrame() }
        }

        private func reconcileLink() {
            guard activity.wantsLink else {
                stopLink()
                return
            }
            guard displayLink == nil else { return }
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func stopLink() {
            displayLink?.invalidate()
            displayLink = nil
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard activity.wantsLink else {
                stopLink()
                return
            }
            drawFrame()
        }

        private func drawFrame() {
            guard activity.wantsFrame, !inFlight, let layer = layer as? CAMetalLayer, let window else { return }
            let requested = CACurrentMediaTime()
            let appearance =
                effectiveAppearance.bestMatch(from: [
                    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                ]) ?? .aqua
            let frame = GraphRendererSpikeFrame(
                size: bounds.size, scale: window.backingScaleFactor, appearance: appearance)
            guard frame.drawableSize.width >= 1, frame.drawableSize.height >= 1 else { return }
            if layer.contentsScale != frame.scale { layer.contentsScale = frame.scale }
            if layer.drawableSize != frame.drawableSize { layer.drawableSize = frame.drawableSize }
            guard let buffer = queue.makeCommandBuffer(), let drawable = layer.nextDrawable() else { return }

            let pass = MTLRenderPassDescriptor()
            let color = Self.color(frame.ground)
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColorMake(
                Double(color.x), Double(color.y), Double(color.z), 1)
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let radius = scene.radius(in: frame.size)
            var uniforms = Uniforms(
                grid: SIMD2(UInt32(scene.columns), UInt32(scene.rows)),
                radius: SIMD2(Float(radius / frame.size.width), Float(radius / frame.size.height)),
                color: Self.color(frame.border), selectionColor: Self.color(frame.selection),
                selected: selected.map(UInt32.init) ?? .max)
            encoder.setRenderPipelineState(edges)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 2, instanceCount: scene.count)
            uniforms.color = Self.color(frame.ink)
            encoder.setRenderPipelineState(nodes)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.count)
            encoder.endEncoding()

            if let onPresented {
                drawable.addPresentedHandler { presented in
                    let time = presented.presentedTime
                    Task { @MainActor in onPresented(requested, time) }
                }
            }
            buffer.addCompletedHandler { [weak self] buffer in
                let completed = buffer.status == .completed
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if completed { completedFrames += 1 }
                    inFlight = false
                    if dirty && activity.wantsFrame { needsDisplay = true }
                }
            }
            inFlight = true
            dirty = false
            submittedFrames += 1
            buffer.present(drawable)
            buffer.commit()
        }

        private static func pipeline(
            device: any MTLDevice, library: any MTLLibrary, vertex: String, fragment: String
        ) throws -> any MTLRenderPipelineState {
            guard let vert = library.makeFunction(name: vertex), let frag = library.makeFunction(name: fragment) else {
                throw SetupError.missingShader
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vert
            descriptor.fragmentFunction = frag
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        private static func color(_ rgb: UInt32) -> SIMD4<Float> {
            SIMD4(Float((rgb >> 16) & 255) / 255, Float((rgb >> 8) & 255) / 255, Float(rgb & 255) / 255, 1)
        }

        // Keep the MSL with the Debug-only spike. This deliberately does not affect either shipping metallib.
        private static let shader = """
            #include <metal_stdlib>
            using namespace metal;
            struct Uniforms { uint2 grid; float2 radius; float4 color; float4 selectionColor; uint selected; };
            struct Vertex {
                float4 position [[position]];
                float2 local;
                float4 color;
                uint shape [[flat]];
            };
            float2 center(uint id, uint2 grid) {
                return (float2(id % grid.x, id / grid.x) + 0.5) / float2(grid);
            }
            float4 clip(float2 position) { return float4(position * float2(2, -2) + float2(-1, 1), 0, 1); }
            vertex Vertex nodeVertex(uint v [[vertex_id]], uint id [[instance_id]], constant Uniforms &u [[buffer(0)]]) {
                float2 local = float2(v % 2, v / 2) * 2 - 1;
                return {clip(center(id, u.grid) + local * u.radius), local,
                        id == u.selected ? u.selectionColor : u.color, id % 3};
            }
            vertex Vertex edgeVertex(uint v [[vertex_id]], uint id [[instance_id]], constant Uniforms &u [[buffer(0)]]) {
                uint previous = id % u.grid.x == 0 ? id : id - 1;
                return {clip(center(v == 0 ? previous : id, u.grid)), float2(0), u.color, 0};
            }
            fragment float4 nodeColor(Vertex in [[stage_in]]) {
                float2 p = abs(in.local);
                float d = in.shape == 0 ? length(p) : in.shape == 1 ? max(p.x, p.y) : p.x + p.y;
                if (d > 1) { discard_fragment(); }
                return in.color;
            }
            fragment float4 edgeColor(Vertex in [[stage_in]]) { return in.color; }
            """
    }
#endif
