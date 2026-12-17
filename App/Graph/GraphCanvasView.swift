import AppKit
import HaloCore
import HaloData
import HaloUI
import Metal
import QuartzCore
import SwiftUI

/// The controller closes the notes gate synchronously. The shared resource guard also covers its own hold-over.
struct GraphCanvasAdmission {
    let gate: NotesWorkGate
    let resources: any LanguageModelInstalls

    var allowed: Bool { !gate.isHeld && !resources.isGuardHeld }

    func wait() async throws {
        while !allowed {
            try await gate.waitForVaultWork()
            if resources.isGuardHeld {
                for await held in resources.guardChanges() where !held { break }
            }
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
    }
}

nonisolated struct GraphCanvasViewport: Sendable {
    private let centers: [CGPoint]
    let size: CGSize

    init(points: [SIMD2<Double>], size: CGSize) {
        self.size = size
        guard var low = points.first else {
            centers = []
            return
        }
        var high = low
        for point in points {
            low = SIMD2(min(low.x, point.x), min(low.y, point.y))
            high = SIMD2(max(high.x, point.x), max(high.y, point.y))
        }
        let center = (high + low) / 2
        let scale = max(0, min((size.width - 32) / max(1, high.x - low.x), (size.height - 32) / max(1, high.y - low.y)))
        centers = points.map {
            let p = ($0 - center) * scale
            return CGPoint(x: size.width / 2 + p.x, y: size.height / 2 + p.y)
        }
    }

    func point(at index: Int) -> CGPoint { centers[index] }

    func hit(at point: CGPoint) -> Int? {
        var closest: Int?
        var limit = 100.0
        for (index, center) in centers.enumerated() {
            let dx = center.x - point.x
            let dy = center.y - point.y
            let squared = dx * dx + dy * dy
            if squared <= limit {
                closest = index
                limit = squared
            }
        }
        return closest
    }
}

/// Only nextDrawable crosses to the worker. AppKit owns attachment and sizing, and the host allows one request at a time.
private nonisolated struct GraphDrawableSource: @unchecked Sendable {
    let layer: CAMetalLayer
    func next() -> (any CAMetalDrawable)? { layer.nextDrawable() }
}

nonisolated struct GraphCanvasRenderer: Sendable {
    enum Failure: Error { case unavailable }

    private struct Pipelines: Sendable {
        let queue: any MTLCommandQueue
        let nodes: any MTLRenderPipelineState
        let edges: any MTLRenderPipelineState

        static let shared = try? Pipelines()

        init() throws {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                throw Failure.unavailable
            }
            self.queue = queue
            let library = try device.makeLibrary(source: GraphCanvasShaders.source, options: nil)
            func pipeline(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            nodes = try pipeline("graphNode", "graphShape")
            edges = try pipeline("graphEdge", "graphLine")
        }
    }

    // The worker finishes encoding before transfer and keeps no reference. Only the main actor submits once.
    fileprivate struct Frame: @unchecked Sendable {
        let buffer: any MTLCommandBuffer
    }

    private struct Uniforms {
        let ink: SIMD4<Float>
        let line: SIMD4<Float>
        let size: SIMD2<Float>
        let selected: UInt32
        let stroke: Float
        let isPreview: UInt32
    }

    let scene: GraphCanvasScene
    private let snapshot: GraphSnapshot
    private let pipelines: Pipelines
    // Metal reads this copy for the lifetime of the scene. No CPU mapping or subsequent writes are exposed.
    private struct EdgeBuffer: @unchecked Sendable {
        let storage: any MTLBuffer
    }

    private let edgeBuffer: EdgeBuffer
    var device: any MTLDevice { pipelines.queue.device }

    init(scene: GraphCanvasScene, snapshot: GraphSnapshot) async throws {
        self.scene = scene
        self.snapshot = snapshot
        (pipelines, edgeBuffer) = try await Self.prepare(scene)
    }

    @concurrent private static func prepare(_ scene: GraphCanvasScene) async throws -> (Pipelines, EdgeBuffer) {
        guard let pipelines = Pipelines.shared, !scene.nodes.isEmpty, !scene.edges.isEmpty else {
            throw Failure.unavailable
        }
        let edges = try scene.edges.enumerated().map { index, edge in
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            return SIMD4<UInt32>(
                UInt32(edge.source), UInt32(edge.target), edge.status == .accepted ? 0 : 1,
                edge.layer == .mention ? 1 : 0)
        }
        guard
            let buffer = pipelines.queue.device.makeBuffer(
                bytes: edges, length: edges.count * MemoryLayout<SIMD4<UInt32>>.stride)
        else { throw Failure.unavailable }
        return (pipelines, EdgeBuffer(storage: buffer))
    }

    private static func shape(_ kind: GraphNodeSummary.Kind) -> Float {
        switch kind {
        case .note: 0
        case .meeting: 1
        case .person: 2
        case .organization: 3
        case .project: 4
        case .topic: 5
        case .place: 6
        case .event: 7
        }
    }

    @concurrent fileprivate func encode(
        source: GraphDrawableSource, size: CGSize, selectedID: String?, preview: GraphTimeFilter?,
        appearance: NSAppearance.Name,
        contrast: Bool, presented: @escaping @Sendable (GraphCanvasViewport) -> Void
    ) async throws -> Frame {
        func color(_ token: ColorToken) -> SIMD4<Float> {
            let rgb = token.value(for: appearance)
            return SIMD4(Float((rgb >> 16) & 255) / 255, Float((rgb >> 8) & 255) / 255, Float(rgb & 255) / 255, 1)
        }
        try Task.checkCancellation()
        let mask: GraphSnapshot.Visibility? = try preview.flatMap { filter in
            guard snapshot.canPreview(filter) else { return nil }
            return try snapshot.preview(filter, checking: { try Task.checkCancellation() })
        }
        let viewport = GraphCanvasViewport(points: scene.positions, size: size)
        var selected = UInt32.max
        let nodes = try scene.nodes.enumerated().map { index, node in
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let point = viewport.point(at: index)
            if node.id == selectedID { selected = UInt32(index) }
            return SIMD4<Float>(
                Float(point.x), Float(point.y), Self.shape(node.kind), mask?.nodes[index] == false ? 0 : 1)
        }
        let edgeVisibility: any MTLBuffer
        if let mask {
            let flags = mask.edges.map { UInt8($0 ? 1 : 0) }
            guard let buffer = device.makeBuffer(bytes: flags, length: flags.count) else { throw Failure.unavailable }
            edgeVisibility = buffer
        } else {
            // The shader reads this slot only for a preview.
            edgeVisibility = edgeBuffer.storage
        }
        guard let vertices = device.makeBuffer(bytes: nodes, length: nodes.count * MemoryLayout<SIMD4<Float>>.stride),
            let buffer = pipelines.queue.makeCommandBuffer(), let drawable = source.next()
        else { throw Failure.unavailable }
        try Task.checkCancellation()
        let pass = MTLRenderPassDescriptor()
        let ground = color(HaloTokens.Color.ground)
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(ground.x), Double(ground.y), Double(ground.z), 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.unavailable }
        var uniforms = Uniforms(
            ink: color(HaloTokens.Color.ink), line: color(contrast ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3),
            size: SIMD2(Float(size.width), Float(size.height)), selected: selected, stroke: contrast ? 1.5 : 1,
            isPreview: mask == nil ? 0 : 1)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setVertexBuffer(vertices, offset: 0, index: 1)
        encoder.setVertexBuffer(edgeBuffer.storage, offset: 0, index: 2)
        encoder.setVertexBuffer(edgeVisibility, offset: 0, index: 3)
        encoder.setRenderPipelineState(pipelines.edges)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.edges.count)
        encoder.setRenderPipelineState(pipelines.nodes)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.nodes.count)
        encoder.endEncoding()
        drawable.addPresentedHandler { drawable in
            if drawable.presentedTime > 0 { presented(viewport) }
        }
        buffer.present(drawable)
        return Frame(buffer: buffer)
    }
}

@MainActor final class GraphCanvasView: NSView {
    private let renderer: GraphCanvasRenderer
    private let admission: GraphCanvasAdmission
    private let isCurrent: () -> Bool
    private let select: (String) -> Void
    private let failed: () -> Void
    private var pending: Task<Void, Never>?
    private var presentationRetry: Task<Void, Never>?
    private var presentedRevision: Int?
    private var retriesLeft = 0
    private var inFlight = false
    private var dirty = true
    private var selectedID: String?
    private var preview: GraphTimeFilter?
    private var revision = 0
    private(set) var submittedFrames = 0
    private(set) var presentedFrames = 0
    private(set) var viewport: GraphCanvasViewport?
    private(set) var surface: CAMetalLayer?

    init(
        renderer: GraphCanvasRenderer, admission: GraphCanvasAdmission, isCurrent: @escaping () -> Bool,
        select: @escaping (String) -> Void, failed: @escaping () -> Void
    ) {
        self.renderer = renderer
        self.admission = admission
        self.isCurrent = isCurrent
        self.select = select
        self.failed = failed
        super.init(frame: .zero)
        let host = CALayer()
        let surface = CAMetalLayer()
        surface.device = renderer.device
        surface.pixelFormat = .bgra8Unorm
        surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        host.addSublayer(surface)
        layer = host
        wantsLayer = true
        self.surface = surface
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Graph canvas")
        setAccessibilityHelp("Choose List to navigate all items with the keyboard.")
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(invalidateFrame),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    func retire() {
        cancelPresentationRetry()
        pending?.cancel()
        pending = nil
        viewport = nil
        surface?.isHidden = true
        surface?.removeFromSuperlayer()
        surface = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        pending?.cancel()
        cancelPresentationRetry()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(invalidateFrame), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
        }
        invalidateFrame()
    }

    override func viewDidHide() {
        super.viewDidHide()
        pending?.cancel()
        cancelPresentationRetry()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        invalidateFrame()
    }

    override func layout() {
        super.layout()
        if surface?.frame != bounds {
            viewport = nil
            invalidateFrame()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateFrame()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateFrame()
    }

    override func mouseDown(with event: NSEvent) {
        guard preview == nil, surface != nil, isCurrent(), let viewport, viewport.size == bounds.size,
            let index = viewport.hit(at: convert(event.locationInWindow, from: nil))
        else { return }
        select(renderer.scene.nodes[index].id)
    }

    func update(selectedID: String?, preview: GraphTimeFilter? = nil) {
        guard selectedID != self.selectedID || preview != self.preview else { return }
        if preview != self.preview { viewport = nil }
        self.selectedID = selectedID
        self.preview = preview
        invalidateFrame()
    }

    private var visible: Bool {
        window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
            && bounds.width > 0 && bounds.height > 0
    }

    @objc private func invalidateFrame() {
        revision += 1
        retriesLeft = 4
        cancelPresentationRetry()
        dirty = true
        schedule()
    }

    private func schedule() {
        guard surface != nil, dirty, !inFlight, pending == nil, visible else { return }
        pending = Task { [weak self, admission] in
            defer {
                self?.pending = nil
                self?.schedule()
            }
            do {
                try await admission.wait()
                guard let self, let surface, visible, isCurrent(), let window else {
                    self?.dirty = false
                    return
                }
                let version = revision
                dirty = false
                let scale = window.backingScaleFactor
                let size = bounds.size
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                surface.frame = bounds
                surface.contentsScale = scale
                surface.drawableSize = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
                CATransaction.commit()
                let appearance = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
                let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                let frame = try await renderer.encode(
                    source: GraphDrawableSource(layer: surface), size: size, selectedID: selectedID, preview: preview,
                    appearance: appearance, contrast: contrast
                ) { [weak self] hitMap in
                    Task { @MainActor [weak self] in
                        guard let self, self.surface != nil, version == revision, visible, isCurrent() else { return }
                        viewport = hitMap
                        presentedRevision = version
                        cancelPresentationRetry()
                        presentedFrames += 1
                    }
                }
                guard !Task.isCancelled, self.surface === surface, visible, isCurrent(), version == revision else {
                    return
                }
                guard presentedRevision != version else { return }
                guard admission.allowed else {
                    dirty = true
                    return
                }
                frame.buffer.addCompletedHandler { [weak self] command in
                    let success = command.status == .completed
                    Task { @MainActor [weak self] in
                        guard let self, self.surface != nil else { return }
                        inFlight = false
                        if !success, visible, version == revision {
                            fail()
                        } else if dirty {
                            schedule()
                        } else {
                            retryUnpresentedFrame(version)
                        }
                    }
                }
                inFlight = true
                submittedFrames += 1
                frame.buffer.commit()
            } catch {
                if let self, !Task.isCancelled, visible, !dirty { fail() }
            }
        }
    }

    private func cancelPresentationRetry() {
        presentationRetry?.cancel()
        presentationRetry = nil
    }

    /// Metal can finish a command without presenting its drawable. Retry only a current dirty
    /// revision, then fall back to the list. There is no frame loop once it has been displayed.
    private func retryUnpresentedFrame(_ version: Int) {
        guard version == revision, presentedRevision != version, visible, isCurrent() else { return }
        presentationRetry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
            guard let self, version == revision, presentedRevision != version, visible, isCurrent() else { return }
            presentationRetry = nil
            guard retriesLeft > 0 else {
                fail()
                return
            }
            retriesLeft -= 1
            dirty = true
            schedule()
        }
    }

    private func fail() {
        guard surface != nil, isCurrent() else { return }
        retire()
        failed()
    }
}

struct GraphCanvasSurface: NSViewRepresentable {
    let renderer: GraphCanvasRenderer
    let admission: GraphCanvasAdmission
    let isCurrent: () -> Bool
    let preview: GraphTimeFilter?
    @Binding var selectedID: String?
    let failed: () -> Void

    func makeNSView(context: Context) -> GraphCanvasView {
        GraphCanvasView(
            renderer: renderer, admission: admission, isCurrent: isCurrent, select: { selectedID = $0 }, failed: failed)
    }

    func updateNSView(_ view: GraphCanvasView, context: Context) {
        view.update(selectedID: selectedID, preview: preview)
    }

    static func dismantleNSView(_ view: GraphCanvasView, coordinator: ()) { view.retire() }
}

struct GraphBrowser: View {
    let result: GraphSectionModel.Content
    let admission: GraphCanvasAdmission?
    let calendar: Calendar
    let preview: GraphTimeFilter?
    @Binding var showsCanvas: Bool
    @Binding var selectedID: String?
    let isCurrent: () -> Bool
    @State private var renderer: GraphCanvasRenderer?
    @State private var guarded = false
    @State private var unavailable = false

    var body: some View {
        Group {
            if showsCanvas, let renderer, let admission {
                ZStack(alignment: .topLeading) {
                    GraphCanvasSurface(
                        renderer: renderer, admission: admission, isCurrent: isCurrent, preview: preview,
                        selectedID: $selectedID, failed: fallback
                    )
                    .accessibilityHidden(preview != nil)
                    if let preview {
                        if result.snapshot.canPreview(preview) {
                            Text("Preview of loaded evidence")
                                .padding(HaloTokens.Spacing.sm)
                                .background(HaloTokens.Color.ground.color)
                                .allowsHitTesting(false)
                        } else {
                            Text("Apply the dates to load matching connections.")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(HaloTokens.Color.ground.color)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    if unavailable {
                        Text("Canvas unavailable. Showing connections as a list.")
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .padding(HaloTokens.Spacing.sm)
                    }
                    List(result.nodes, id: \.id, selection: $selectedID) { node in
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                            Text(node.title).haloTextStyle(HaloTokens.Typography.body)
                            Text(node.kind.rawValue.capitalized).foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                        .tag(node.id)
                    }
                    .accessibilityLabel("Graph as list")
                }
            }
        }
        .task {
            guard let admission else { return }
            let changes = admission.resources.guardChanges()
            guarded = admission.resources.isGuardHeld
            for await held in changes { guarded = held }
        }
        .task(id: showsCanvas && !guarded) {
            guard showsCanvas, !guarded, renderer == nil, let admission else { return }
            unavailable = false
            do {
                try await admission.wait()
                let scene = try await GraphCanvasScene.build(
                    snapshot: result.snapshot, calendar: calendar, presentationID: result.presentationID)
                try await admission.wait()
                let prepared = try await GraphCanvasRenderer(scene: scene, snapshot: result.snapshot)
                guard !Task.isCancelled, isCurrent() else { return }
                renderer = prepared
            } catch {
                if !Task.isCancelled && isCurrent() { fallback() }
            }
        }
    }

    private func fallback() {
        renderer = nil
        unavailable = true
        showsCanvas = false
    }
}
