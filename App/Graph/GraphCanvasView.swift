import AppKit
import HaloCore
import HaloData
import HaloUI
import Metal
import QuartzCore
import SwiftUI

/// The controller closes the notes gate synchronously. The shared resource guard also covers its own hold-over.
@MainActor struct GraphCanvasAdmission {
    let gate: NotesWorkGate
    let resources: any LanguageModelInstalls

    var shouldPause: (@Sendable () -> Bool)? = nil
    /// A meeting is being recorded or is paused. Only background reading stops for it.
    var isRecordingMeeting: (@MainActor () -> Bool)? = nil

    var layoutWait: @Sendable () async throws -> Void {
        { [workAdmission = gate.workAdmission, shouldPause] in
            if let shouldPause, !shouldPause(), workAdmission.allowsWork { return }
            try await self.wait()
        }
    }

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

/// Offset is measured in viewport fractions. Resize retains the camera without changing layout.
nonisolated struct GraphCamera: Sendable, Equatable {
    private(set) var zoom: CGFloat = 1
    private(set) var offset = CGPoint.zero
    private var revealedExtent = CGPoint.zero

    func moved(by delta: CGPoint, in size: CGSize) -> Self {
        guard size.width > 0, size.height > 0, delta.x.isFinite, delta.y.isFinite else { return self }
        var next = self
        let limit = zoom * 0.5 + 0.4
        let xLimit = max(limit, revealedExtent.x * zoom)
        let yLimit = max(limit, revealedExtent.y * zoom)
        next.offset.x = min(xLimit, max(-xLimit, offset.x + delta.x / size.width))
        next.offset.y = min(yLimit, max(-yLimit, offset.y + delta.y / size.height))
        return next
    }

    func centering(_ point: CGPoint, in size: CGSize) -> Self {
        var next = self
        next.offset.x += 0.5 - point.x / size.width
        next.offset.y += 0.5 - point.y / size.height
        // A dragged pin can sit beyond the initial layout bounds, especially after resizing.
        next.revealedExtent.x = max(revealedExtent.x, abs(next.offset.x) / zoom)
        next.revealedExtent.y = max(revealedExtent.y, abs(next.offset.y) / zoom)
        return next
    }

    func refitted(from old: GraphFit, to new: GraphFit, in size: CGSize) -> Self {
        guard self != GraphCamera(), old.scale > 0, new.scale > 0 else { return self }
        var next = self
        next.zoom = min(8, max(0.5, zoom * old.scale / new.scale))
        let ratio = next.zoom * new.scale / (zoom * old.scale)
        let shift = (new.center - old.center) * (next.zoom * new.scale)
        next.offset = CGPoint(
            x: offset.x * ratio + shift.x / size.width,
            y: offset.y * ratio + shift.y / size.height)
        next.revealedExtent = CGPoint(
            x: max(revealedExtent.x, abs(next.offset.x) / next.zoom),
            y: max(revealedExtent.y, abs(next.offset.y) / next.zoom))
        return next
    }

    func scaled(by factor: CGFloat, at anchor: CGPoint, in size: CGSize) -> Self {
        guard factor.isFinite, factor > 0, anchor.x.isFinite, anchor.y.isFinite else { return self }
        var next = self
        next.zoom = min(8, max(0.5, zoom * factor))
        let ratio = 1 - next.zoom / zoom
        return next.moved(
            by: CGPoint(
                x: (anchor.x - size.width * (0.5 + offset.x)) * ratio,
                y: (anchor.y - size.height * (0.5 + offset.y)) * ratio), in: size)
    }
}

nonisolated struct GraphFit {
    let center: SIMD2<Double>
    let scale: Double

    init(_ points: [SIMD2<Double>], size: CGSize, including: (Int) -> Bool = { _ in true }) {
        guard let first = points.indices.first(where: including) else {
            center = .zero
            scale = 0
            return
        }
        var low = points[first]
        var high = low
        for index in first..<points.count where including(index) {
            let point = points[index]
            low = SIMD2(min(low.x, point.x), min(low.y, point.y))
            high = SIMD2(max(high.x, point.x), max(high.y, point.y))
        }
        center = (high + low) / 2
        scale = max(0, min((size.width - 32) / max(1, high.x - low.x), (size.height - 32) / max(1, high.y - low.y)))
    }
}

nonisolated struct GraphCanvasViewport: Sendable {
    let pointsPerUnit: Double
    private let centers: [CGPoint]
    let size: CGSize
    let camera: GraphCamera
    let visibleRanks: [Int]
    /// What this frame draws. Pointer hits read it, so nothing answers for a node or an edge that is not on
    /// screen. Nil means everything is drawn, for the tests that build a viewport on their own.
    private let drawn: GraphSnapshot.Visibility?
    #if DEBUG
        nonisolated struct Measurement: Sendable {
            static let enabled = ProcessInfo.processInfo.environment["HALO_GRAPH_WINDOW_PERF"] != nil
            let scope: UUID
            let camera: GraphCamera
            let nodes: Int
            let edges: Int
            let labels: Int
            let preview: Bool
            let filterMS: Double
            let presented: CFTimeInterval
        }
        var measurement: Measurement?
    #endif

    init(
        points: [SIMD2<Double>], size: CGSize, camera: GraphCamera = GraphCamera(), ranked: [Int] = [],
        overrides: [Int: SIMD2<Double>] = [:], drawn: GraphSnapshot.Visibility? = nil, fit: GraphFit? = nil
    ) {
        self.drawn = drawn
        self.camera = camera
        self.size = size
        let fit = fit ?? GraphFit(points, size: size)
        let center = fit.center
        let scale = fit.scale
        pointsPerUnit = scale * camera.zoom
        let positions = points.enumerated().map { index, point in
            let p = ((overrides[index] ?? point) - center) * scale
            return CGPoint(
                x: size.width * (0.5 + camera.offset.x) + p.x * camera.zoom,
                y: size.height * (0.5 + camera.offset.y) + p.y * camera.zoom)
        }
        centers = positions
        let bounds = CGRect(origin: .zero, size: size)
        visibleRanks = Array(ranked.lazy.filter { bounds.contains(positions[$0]) }.prefix(200))
    }

    func contains(_ index: Int) -> Bool {
        CGRect(origin: .zero, size: size).contains(centers[index])
    }

    func isDrawn(_ index: Int) -> Bool { drawn?.nodes[index] ?? true }

    func point(at index: Int) -> CGPoint { centers[index] }

    func cameraRevealing(_ index: Int) -> GraphCamera {
        guard !contains(index) else { return camera }
        return camera.centering(point(at: index), in: size)
    }

    enum EdgeHit: Sendable, Equatable {
        case single(Int)
        case nearby(Int)
    }

    @concurrent func edgeHit(
        at point: CGPoint, edges: [GraphSnapshot.Edge], wait: @Sendable () async throws -> Void
    ) async throws -> EdgeHit? {
        var nearest = CGFloat.infinity
        var second = CGFloat.infinity
        var best = 0
        var count = 0
        for (index, edge) in edges.enumerated() {
            if index.isMultiple(of: 512) {
                try Task.checkCancellation()
                try await wait()
            }
            guard drawn?.edges[index] ?? true else { continue }
            let a = centers[edge.source]
            let b = centers[edge.target]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { continue }
            let x = point.x - a.x
            let y = point.y - a.y
            let t = min(1, max(0, (x * dx + y * dy) / lengthSquared))
            let distance = hypot(x - t * dx, y - t * dy)
            guard distance <= 4 else { continue }
            count += 1
            if distance < nearest {
                second = nearest
                nearest = distance
                best = index
            } else {
                second = min(second, distance)
            }
        }
        guard count > 0 else { return nil }
        return second - nearest <= 1 ? .nearby(count) : .single(best)
    }

    func hit(at point: CGPoint) -> Int? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        var closest: Int?
        var limit = 100.0
        for (index, center) in centers.enumerated() {
            let dx = center.x - point.x
            let dy = center.y - point.y
            let squared = dx * dx + dy * dy
            if squared <= limit, isDrawn(index), contains(index) {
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
        let labels: any MTLRenderPipelineState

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
            labels = try pipeline("graphLabel", "graphCoverage")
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
        let highlight: UInt32
    }

    private(set) var scene: GraphCanvasScene

    // Only frames from the same browser's immutable snapshot and presentation share indexed GPU resources.
    func replacingGeometry(_ frame: GraphCanvasScene) -> Self {
        precondition(frame.presentationID == scene.presentationID)
        var copy = self
        copy.scene = frame
        return copy
    }

    fileprivate let snapshot: GraphSnapshot
    private let pipelines: Pipelines
    // Metal reads this copy for the lifetime of the scene. No CPU mapping or subsequent writes are exposed.
    private struct EdgeBuffer: @unchecked Sendable {
        let storage: any MTLBuffer
    }

    #if DEBUG
        /// Whether this Mac has a Metal device that can build the canvas pipelines. Some CI hosts have none.
        static var isAvailable: Bool { Pipelines.shared != nil }
    #endif

    private let edgeBuffer: EdgeBuffer
    /// The edges drawn by default, so an ordinary pan or zoom frame builds no mask of its own.
    private let defaultEdges: EdgeBuffer
    let ranked: [Int]
    var device: any MTLDevice { pipelines.queue.device }

    private let playMasks: [Date: GraphSnapshot.Visibility]?

    init(
        scene: GraphCanvasScene, snapshot: GraphSnapshot, playMasks: [Date: GraphSnapshot.Visibility]? = nil
    ) async throws {
        self.playMasks = playMasks
        self.scene = scene
        self.snapshot = snapshot
        (pipelines, edgeBuffer, defaultEdges, ranked) = try await Self.prepare(
            scene, degree: snapshot.acceptedDegrees)
    }

    @concurrent private static func prepare(
        _ scene: GraphCanvasScene, degree: [Int]
    ) async throws -> (Pipelines, EdgeBuffer, EdgeBuffer, [Int]) {
        guard let pipelines = Pipelines.shared, !scene.nodes.isEmpty else { throw Failure.unavailable }
        // One item with no drawn connection is still a picture. Metal has no empty buffer, so it gets an unused slot.
        var edges = try scene.edges.enumerated().map { index, edge in
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            return SIMD4<UInt32>(
                UInt32(edge.source), UInt32(edge.target), edge.status == .accepted ? 0 : 1,
                edge.layer == .mention ? 1 : 0)
        }
        if edges.isEmpty { edges = [.zero] }
        guard
            let buffer = pipelines.queue.device.makeBuffer(
                bytes: edges, length: edges.count * MemoryLayout<SIMD4<UInt32>>.stride),
            let visible = Self.flags(scene.presentation.edges, device: pipelines.queue.device)
        else { throw Failure.unavailable }
        let ranked = degree.indices.filter { scene.presentation.nodes[$0] }.sorted { a, b in
            degree[a] == degree[b] ? scene.nodes[a].id < scene.nodes[b].id : degree[a] > degree[b]
        }
        return (pipelines, EdgeBuffer(storage: buffer), visible, ranked)
    }

    private static func flags(_ edges: [Bool], device: any MTLDevice) -> EdgeBuffer? {
        let bytes: [UInt8] = edges.isEmpty ? [0] : edges.map { UInt8($0 ? 1 : 0) }
        return device.makeBuffer(bytes: bytes, length: bytes.count).map { EdgeBuffer(storage: $0) }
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
        highlight: Bool, overrides: [Int: SIMD2<Double>], scale: CGFloat, camera: GraphCamera, focus: Int?, hover: Int?,
        previous: GraphLabelAtlas?,
        appearance: NSAppearance.Name,
        contrast: Bool, presented: @escaping @Sendable (GraphCanvasViewport, GraphLabelAtlas?, Int) -> Void
    ) async throws -> Frame {
        func color(_ token: ColorToken) -> SIMD4<Float> {
            let rgb = token.value(for: appearance)
            return SIMD4(Float((rgb >> 16) & 255) / 255, Float((rgb >> 8) & 255) / 255, Float(rgb & 255) / 255, 1)
        }
        try Task.checkCancellation()
        #if DEBUG
            let filterStart = CACurrentMediaTime()
        #endif
        let selectedIndex = selectedID.flatMap { id in scene.nodes.firstIndex { $0.id == id } }
        let emphasized = [focus, hover].compactMap { $0 }
        let drawn = scene.visibility(selected: selectedIndex, emphasized: emphasized, in: snapshot)
        let previewMask: GraphSnapshot.Visibility?
        if let playMasks {
            guard case .asOf(let instant)? = preview, let frame = playMasks[instant] else { throw Failure.unavailable }
            previewMask = frame
        } else if let preview, snapshot.canPreview(preview) {
            previewMask = try snapshot.preview(preview, checking: { try Task.checkCancellation() })
        } else {
            previewMask = nil
        }
        let mask = previewMask.map(drawn.intersection) ?? drawn
        #if DEBUG
            let filterMS = (CACurrentMediaTime() - filterStart) * 1_000
        #endif
        let viewport = GraphCanvasViewport(
            points: scene.positions, size: size, camera: camera, ranked: ranked, overrides: overrides,
            drawn: mask, fit: scene.fit(in: size))
        let selected = selectedIndex.map { mask.nodes[$0] ? UInt32($0) : .max } ?? UInt32.max
        let nodes = try scene.nodes.enumerated().map { index, node in
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let point = viewport.point(at: index)
            return SIMD4<Float>(
                Float(point.x), Float(point.y), Self.shape(node.kind), mask.nodes[index] ? 1 : 0)
        }
        let order = GraphLabelAtlas.candidates(
            ranked: viewport.visibleRanks,
            priority: [selected == .max ? nil : Int(selected), focus, hover].compactMap { $0 }.filter(viewport.contains)
        )
        let atlas =
            try preview == nil
            ? GraphLabelAtlas.prepare(scene: scene, order: order, scale: scale, device: device, previous: previous)
            : nil
        let quads = atlas?.quads(order: order, viewport: viewport) ?? []
        let ordinary = previewMask == nil && selectedIndex == nil && emphasized.isEmpty
        guard let edgeVisibility = ordinary ? defaultEdges : Self.flags(mask.edges, device: device),
            let vertices = device.makeBuffer(bytes: nodes, length: nodes.count * MemoryLayout<SIMD4<Float>>.stride),
            let buffer = pipelines.queue.makeCommandBuffer(), let drawable = source.next()
        else { throw Failure.unavailable }
        try Task.checkCancellation()
        let pass = MTLRenderPassDescriptor()
        var ground = color(HaloTokens.Color.ground)
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(ground.x), Double(ground.y), Double(ground.z), 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.unavailable }
        var uniforms = Uniforms(
            ink: color(HaloTokens.Color.ink), line: color(contrast ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3),
            size: SIMD2(Float(size.width), Float(size.height)), selected: selected, stroke: contrast ? 1.5 : 1,
            highlight: highlight && preview == nil ? 1 : 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setVertexBuffer(vertices, offset: 0, index: 1)
        encoder.setVertexBuffer(edgeBuffer.storage, offset: 0, index: 2)
        encoder.setVertexBuffer(edgeVisibility.storage, offset: 0, index: 3)
        if !scene.edges.isEmpty {
            encoder.setRenderPipelineState(pipelines.edges)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.edges.count)
        }
        encoder.setRenderPipelineState(pipelines.nodes)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.nodes.count)
        if let atlas, !quads.isEmpty {
            encoder.setRenderPipelineState(pipelines.labels)
            encoder.setVertexBytes(quads, length: quads.count * MemoryLayout<GraphLabelAtlas.Quad>.stride, index: 1)
            encoder.setFragmentTexture(atlas.texture, index: 0)
            encoder.setFragmentBytes(&ground, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quads.count)
        }
        encoder.endEncoding()
        drawable.addPresentedHandler { drawable in
            guard drawable.presentedTime > 0 else { return }
            #if DEBUG
                if GraphCanvasViewport.Measurement.enabled {
                    var measured = viewport
                    let visible = scene.positions.indices.count { viewport.contains($0) && mask.nodes[$0] }
                    // All edges are inside a convex viewport if every endpoint is in bounds.
                    let edges = scene.edges.indices.count {
                        mask.edges[$0] && viewport.contains(scene.edges[$0].source)
                            && viewport.contains(scene.edges[$0].target)
                    }
                    measured.measurement = .init(
                        scope: scene.presentationID, camera: viewport.camera, nodes: visible, edges: edges,
                        labels: quads.count, preview: preview != nil, filterMS: filterMS,
                        presented: drawable.presentedTime)
                    presented(measured, atlas, quads.count)
                    return
                }
            #endif
            presented(viewport, atlas, quads.count)
        }
        buffer.present(drawable)
        return Frame(buffer: buffer)
    }
}

@MainActor final class GraphPresentation {
    weak var view: GraphCanvasView?
    var previewPresented: ((GraphTimeFilter) -> Void)?
    private var receipt: AsyncStream<Void>.Continuation?

    func waitForFrame() async throws {
        try Task.checkCancellation()
        if view?.hasCurrentFrame == true { return }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        receipt?.finish()
        receipt = continuation
        for await _ in stream {
            try Task.checkCancellation()
            return
        }
        throw CancellationError()
    }

    func presented() {
        receipt?.yield(())
        cancel()
    }

    func cancel() {
        receipt?.finish()
        receipt = nil
    }
}

@MainActor final class GraphCanvasView: NSView {
    private var renderer: GraphCanvasRenderer
    var presentation: GraphPresentation?
    fileprivate var pausedChanged: ((Bool) -> Void)?
    fileprivate var hasCurrentFrame: Bool {
        visible && preview == nil && viewport != nil && presentedRevision == revision
    }

    func replaceGeometry(_ candidate: GraphCanvasRenderer) throws {
        guard visible, surface != nil, dragStart == nil, admission.allowed, isCurrent(), !hasPreview(),
            preview == nil, candidate.scene.presentationID == renderer.scene.presentationID
        else { throw CancellationError() }
        if camera != GraphCamera() {
            let size = bounds.size
            camera = camera.refitted(
                from: renderer.scene.fit(in: size), to: candidate.scene.fit(in: size), in: size)
        }
        renderer = candidate
        rows = candidate.scene.strata?.rows(of: candidate.scene.nodes) ?? []
        movedPositions.removeAll()
        viewport = nil
        atlas = nil
        presentedLabels = 0
        hover = nil
        invalidateFrame()
    }

    private let admission: GraphCanvasAdmission
    private let isCurrent: () -> Bool
    private let select: (String) -> Void
    private let failed: () -> Void
    private var pending: Task<Void, Never>?
    private var presentationRetry: Task<Void, Never>?
    private var presentedRevision: Int?
    private var lastPresentation = 0
    private var retriesLeft = 0
    private var inFlight = false
    private var dirty = true
    fileprivate var horizontalOnly = false
    fileprivate var cameraChanged: ((GraphCamera) -> Void)?
    fileprivate var camera = GraphCamera()
    fileprivate var commitWebPin: ((String, SIMD2<Double>?) -> Bool)?
    private var pinnedIDs: Set<String>
    private var movedPositions: [Int: SIMD2<Double>] = [:]
    private var dragNode: Int?
    private var tentative: SIMD2<Double>?
    private var dragStart: CGPoint?
    private var dragCamera = GraphCamera()
    private var dragging = false
    private var clearHighlight: (() -> Void)?
    private var selectedID: String?
    private var revealAction: UUID?
    private var needsReveal = false
    private var preview: GraphTimeFilter?
    private(set) var atlas: GraphLabelAtlas?
    private(set) var presentedLabels = 0
    fileprivate var hasPreview: () -> Bool = { false }
    private var edgeTask: Task<Void, Never>?
    private var caption: CALayer?
    /// Strata's months, drawn at the leading edge of each row.
    private var rows: [(band: GraphLayout.Band, node: Int)]
    private(set) var rowLabels: [CATextLayer] = []
    private var tracking: NSTrackingArea?
    private var hover: Int? {
        didSet { if hover != oldValue { invalidateFrame() } }
    }
    private var revision = 0
    private(set) var submittedFrames = 0
    private(set) var presentedFrames = 0
    private(set) var viewport: GraphCanvasViewport?
    private(set) var surface: CAMetalLayer?

    init(
        renderer: GraphCanvasRenderer, admission: GraphCanvasAdmission, isCurrent: @escaping () -> Bool,
        select: @escaping (String) -> Void, failed: @escaping () -> Void,
        commitWebPin: ((String, SIMD2<Double>?) -> Bool)? = nil, pinnedIDs: Set<String> = []
    ) {
        self.pinnedIDs = pinnedIDs
        self.commitWebPin = commitWebPin
        self.renderer = renderer
        rows = renderer.scene.strata?.rows(of: renderer.scene.nodes) ?? []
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

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(invalidateFrame),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    func retire() {
        if presentation?.view === self {
            presentation?.cancel()
            presentation?.view = nil
        }
        pauseReport?.cancel()
        pausedChanged = nil
        cancelPresentationRetry()
        pending?.cancel()
        pending = nil
        viewport = nil
        atlas = nil
        presentedLabels = 0
        camera = GraphCamera()
        needsReveal = false
        clearDrag()
        pinnedIDs.removeAll()
        movedPositions.removeAll()
        elements.removeAll()
        for label in rowLabels { label.removeFromSuperlayer() }
        rowLabels.removeAll()
        rows.removeAll()
        surface?.isHidden = true
        surface?.removeFromSuperlayer()
        surface = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        clearDrag()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        pending?.cancel()
        cancelPresentationRetry()
        viewport = nil
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(clearEdge), name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(invalidateFrame), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
        }
        invalidateFrame()
    }

    override func viewDidHide() {
        super.viewDidHide()
        clearDrag()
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
            clearDrag()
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

    private var elements: [Int: GraphNodeElement] = [:]
    private var focusedIndex: Int?
    private(set) var selectionIndex: Int?

    private var interactive: Bool {
        surface != nil && visible && preview == nil && viewport?.size == bounds.size && isCurrent()
    }

    static func exposedIndices(ranked: [Int], selection: Int?, focus: Int?) -> [Int] {
        var result = Array(ranked.prefix(200))
        for index in [selection, focus].compactMap({ $0 }) where !result.contains(index) {
            if result.count == 200, let last = result.lastIndex(where: { $0 != selection && $0 != focus }) {
                result.remove(at: last)
            }
            result.append(index)
        }
        return result
    }

    private var indices: [Int] {
        guard let viewport else { return [] }
        return Self.exposedIndices(
            ranked: viewport.visibleRanks,
            selection: selectionIndex.flatMap { viewport.contains($0) ? $0 : nil },
            focus: focusedIndex.flatMap { viewport.contains($0) ? $0 : nil })
    }

    override var acceptsFirstResponder: Bool { interactive }
    override var canBecomeKeyView: Bool { interactive }

    override func keyDown(with event: NSEvent) {
        guard interactive, window?.firstResponder === self,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53, dragStart != nil {
            clearDrag()
            invalidateFrame()
            return
        }
        if event.keyCode == 53, !event.modifierFlags.contains(.shift), !event.isARepeat, let clearHighlight {
            clearHighlight()
            return
        }
        let key = event.characters
        if key == "+" || (event.modifierFlags.contains(.shift) == false && (key == "=" || key == "-" || key == "0")) {
            let anchor =
                selectionIndex.flatMap { viewport?.contains($0) == true ? viewport?.point(at: $0) : nil }
                ?? CGPoint(x: bounds.midX, y: bounds.midY)
            moveCamera(
                key == "0" ? GraphCamera() : camera.scaled(by: key == "-" ? 0.8 : 1.25, at: anchor, in: bounds.size))
            return
        }
        guard !event.modifierFlags.contains(.shift) else {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if key?.lowercased() == "p", commitWebPin != nil, modifiers.isEmpty {
            if !event.isARepeat, let selectionIndex, let action = pinAction(selectionIndex) {
                _ = performPin(action, at: selectionIndex)
            }
            return
        }
        let order = indices
        let current = selectionIndex.flatMap { order.firstIndex(of: $0) }
        let position: Int
        switch event.keyCode {
        case 123, 126: position = max(0, (current ?? order.count) - 1)
        case 124, 125: position = min(order.count - 1, (current ?? -1) + 1)
        case 36, 49: position = current ?? 0
        default:
            super.keyDown(with: event)
            return
        }
        guard order.indices.contains(position) else { return }
        select(renderer.scene.nodes[order[position]].id)
    }

    nonisolated fileprivate enum PinAction: String, Equatable, Sendable {
        case pin = "Pin Position"
        case unpin = "Unpin Position"
    }

    fileprivate func exposes(_ index: Int, element: ObjectIdentifier) -> Bool {
        elements[index].map { ObjectIdentifier($0) == element } == true
    }

    fileprivate func pinAction(_ index: Int) -> PinAction? {
        guard interactive, commitWebPin != nil, viewport?.camera == camera, dragStart == nil,
            admission.allowed, indices.contains(index)
        else { return nil }
        return pinnedIDs.contains(renderer.scene.nodes[index].id) ? .unpin : .pin
    }

    fileprivate func performPin(_ action: PinAction, at index: Int) -> Bool {
        guard pinAction(index) == action else { return false }
        let node = renderer.scene.nodes[index].id
        let point = movedPositions[index] ?? renderer.scene.positions[index]
        guard commitWebPin?(node, action == .pin ? point : nil) == true else { return false }
        if action == .pin { pinnedIDs.insert(node) } else { pinnedIDs.remove(node) }
        return true
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        guard interactive else { return [] }
        let kinds = Set(indices.map { renderer.scene.nodes[$0].kind.title })
        return kinds.sorted().map { NSAccessibilityCustomRotor(label: $0, itemSearchDelegate: self) }
    }

    override func accessibilityHelp() -> String? {
        guard interactive else { return nil }
        let total = renderer.scene.nodes.count
        let count = "Showing \(indices.count) of \(total) items."
        let navigation = " Use arrows to select, plus or minus to zoom, and zero to fit."
        let pinHelp = commitWebPin == nil ? "" : " Press P to pin or unpin the selected position."
        return count + navigation + pinHelp + " Choose List for all items."
    }

    override func accessibilityChildren() -> [Any]? {
        guard interactive else { return [] }
        let order = indices
        let kept = Set(order)
        elements = elements.filter { kept.contains($0.key) }
        return order.map { index in
            if let existing = elements[index] { return existing }
            let element = GraphNodeElement(index: index, canvas: self)
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            elements[index] = element
            return element
        }
    }

    fileprivate func node(for index: Int) -> GraphNodeSummary? {
        guard interactive, viewport?.contains(index) == true, elements[index] != nil else { return nil }
        return renderer.scene.nodes[index]
    }

    fileprivate func nodeFrame(_ index: Int) -> NSRect {
        guard let window, interactive, viewport?.contains(index) == true, let point = viewport?.point(at: index) else {
            return .zero
        }
        let local = NSRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20)
        return window.convertToScreen(convert(local, to: nil))
    }

    fileprivate func press(_ index: Int) -> Bool {
        guard let node = node(for: index) else { return false }
        select(node.id)
        return true
    }

    fileprivate func focus(_ index: Int, active: Bool) {
        guard node(for: index) != nil else { return }
        let before = focusedIndex
        if active { focusedIndex = index } else if focusedIndex == index { focusedIndex = nil }
        if before != focusedIndex { invalidateFrame() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    @objc private func clearEdge() {
        edgeTask?.cancel()
        edgeTask = nil
        caption?.removeFromSuperlayer()
        caption = nil
    }

    private var allowsEdge: Bool {
        interactive && !hasPreview() && window?.isKeyWindow == true && dragStart == nil && admission.allowed
            && viewport?.camera == camera && presentedRevision == revision
    }

    override func mouseMoved(with event: NSEvent) {
        clearEdge()
        guard interactive else { return }
        let point = convert(event.locationInWindow, from: nil)
        hover = viewport?.hit(at: point)
        guard hover == nil, dragStart == nil, bounds.contains(point) else { return }
        edgeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
                guard let self, allowsEdge, let viewport else { return }
                let sequence = lastPresentation
                let hit = try await viewport.edgeHit(
                    at: point, edges: renderer.snapshot.edges, wait: admission.layoutWait)
                guard !Task.isCancelled, allowsEdge, lastPresentation == sequence, let hit else { return }
                showEdge(hit, at: point)
            } catch { return }
        }
    }

    /// Names the months of the rows on screen. A row too close to the last named one keeps its place unnamed.
    private func drawRowLabels(in viewport: GraphCanvasViewport) {
        guard let layer, !rows.isEmpty || !rowLabels.isEmpty else { return }
        let height: CGFloat = 18
        var bottom = -CGFloat.infinity
        var used = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for row in rows {
            // Above the row and its item names, or below them for a row at the top edge.
            let line = viewport.point(at: row.node).y
            let y = line >= 44 ? line - 44 : line + 26
            guard line >= 0, y >= bottom, y + height <= bounds.maxY else { continue }
            bottom = y + height
            if used == rowLabels.count {
                let label = CATextLayer()
                label.truncationMode = .end
                layer.addSublayer(label)
                rowLabels.append(label)
            }
            let label = rowLabels[used]
            used += 1
            var title =
                switch row.band {
                case .month(let date): date.formatted(.dateTime.month(.wide).year())
                case .undated: String(localized: "No date")
                }
            if let more = renderer.scene.strata?.more[row.band], more > 0 {
                title += " · " + String(localized: "\(more) more")
            }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                label.string = NSAttributedString(
                    string: title,
                    attributes: [
                        .font: NSFont.preferredFont(forTextStyle: .subheadline, options: [:]),
                        .foregroundColor: NSColor(HaloTokens.Color.ink2.color),
                    ])
            }
            label.contentsScale = window?.backingScaleFactor ?? 1
            label.frame = convertToLayer(
                CGRect(x: HaloTokens.Spacing.lg, y: y, width: max(0, bounds.width - 32), height: height))
        }
        for label in rowLabels[used...] { label.removeFromSuperlayer() }
        rowLabels.removeSubrange(used...)
    }

    private func showEdge(_ hit: GraphCanvasViewport.EdgeHit, at point: CGPoint) {
        let text: String
        switch hit {
        case .nearby(let count):
            text = String(localized: "\(count) connections nearby. Select an endpoint to read Connections.")
        case .single(let index):
            guard let detail = renderer.snapshot.edgeDetail(at: index) else { return }
            let labels = GraphRelationshipLabels(detail)
            let count = detail.proofCount > 1 ? String(localized: " · \(detail.proofCount) pieces of evidence") : ""
            text = "\(labels.relationship)\n\(labels.validity)\n\(labels.provenance)\(count)"
        }
        let padding = HaloTokens.Spacing.sm
        let width = min(320, bounds.width - 2 * padding)
        guard let layer, width > 0 else { return }
        let label = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.preferredFont(forTextStyle: .callout, options: [:]),
                .foregroundColor: NSColor.labelColor,
            ])
        let measured = label.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let size = CGSize(width: ceil(measured.width) + 2 * padding, height: ceil(measured.height) + 2 * padding)
        guard size.width <= bounds.width, size.height <= bounds.height else { return }
        let x = min(point.x + 12, bounds.maxX - size.width)
        let y = point.y + 12 + size.height <= bounds.maxY ? point.y + 12 : point.y - 12 - size.height
        let bubble = CALayer()
        bubble.frame = convertToLayer(CGRect(origin: CGPoint(x: x, y: max(bounds.minY, y)), size: size))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bubble.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        let glyphs = CATextLayer()
        glyphs.string = label
        glyphs.isWrapped = true
        glyphs.contentsScale = window?.backingScaleFactor ?? 1
        glyphs.frame = bubble.bounds.insetBy(dx: padding, dy: padding)
        bubble.addSublayer(glyphs)
        layer.addSublayer(bubble)
        caption = bubble
    }

    override func mouseExited(with event: NSEvent) {
        clearEdge()
        hover = nil
    }

    #if DEBUG
        private(set) var firstMeasurement: GraphCanvasViewport.Measurement?
        var onMeasuredPresentation: ((GraphCanvasViewport.Measurement) -> Void)?
        func requestMeasuredCamera(_ next: GraphCamera) { moveCamera(next) }
    #endif

    // Keep the scoped revision valid while a camera frame is encoding. New input replaces
    // only the next requested transform, so a continuous gesture cannot starve presentation.
    private func moveCamera(_ next: GraphCamera) {
        guard interactive else { return }
        needsReveal = false
        guard next != camera else { return }
        clearEdge()
        if dragNode != nil {
            clearDrag()
            invalidateFrame()
        }
        camera = next
        cameraChanged?(next)
        hover = nil
        retriesLeft = 4
        cancelPresentationRetry()
        dirty = true
        schedule()
    }

    private func clearDrag() {
        clearEdge()
        dragStart = nil
        dragNode = nil
        tentative = nil
        dragging = false
        reportPause()
    }

    private var reportedPause = false
    private var pauseReport: Task<Void, Never>?

    private func reportPause() {
        guard pausedChanged != nil else { return }
        let paused = !visible || dragStart != nil
        guard paused != reportedPause else { return }
        reportedPause = paused
        if paused { presentation?.cancel() }
        pauseReport?.cancel()
        pauseReport = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, surface != nil else { return }
            pausedChanged?(paused)
        }
    }

    private func position(_ index: Int, at point: CGPoint) -> SIMD2<Double>? {
        guard let dragStart, let viewport, viewport.camera == dragCamera, camera == dragCamera,
            viewport.pointsPerUnit > 0, bounds.contains(point), admission.allowed
        else { return nil }
        let delta = SIMD2<Double>(point.x - dragStart.x, horizontalOnly ? 0 : point.y - dragStart.y)
        let result = (movedPositions[index] ?? renderer.scene.positions[index]) + delta / viewport.pointsPerUnit
        return GraphLayout.isValidPosition(result) ? result : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard interactive, commitWebPin == nil || viewport?.camera == camera else { return }
        needsReveal = false
        let needsRedraw = tentative != nil
        clearDrag()
        if needsRedraw { invalidateFrame() }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        dragStart = point
        reportPause()
        dragNode = commitWebPin == nil ? nil : viewport?.hit(at: point)
        dragCamera = camera
    }

    override func mouseDragged(with event: NSEvent) {
        guard interactive, let dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: point.x - dragStart.x, y: point.y - dragStart.y)
        guard dragging || hypot(delta.x, delta.y) >= 3 else { return }
        dragging = true
        if let dragNode {
            tentative = position(dragNode, at: point)
            if !admission.allowed { clearDrag() }
            dirty = true
            schedule()
        } else {
            moveCamera(dragCamera.moved(by: delta, in: bounds.size))
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { clearDrag() }
        if dragging, let index = dragNode {
            let point = convert(event.locationInWindow, from: nil)
            if interactive, let result = position(index, at: point),
                commitWebPin?(renderer.scene.nodes[index].id, result) == true
            {
                movedPositions[index] = result
                pinnedIDs.insert(renderer.scene.nodes[index].id)
            }
            tentative = nil
            invalidateFrame()
            return
        }
        guard interactive, let dragStart, !dragging, let viewport,
            let index = viewport.hit(at: dragStart),
            viewport.hit(at: convert(event.locationInWindow, from: nil)) == index
        else { return }
        select(renderer.scene.nodes[index].id)
    }

    override func scrollWheel(with event: NSEvent) {
        guard interactive, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        moveCamera(
            camera.moved(by: CGPoint(x: event.scrollingDeltaX * step, y: event.scrollingDeltaY * step), in: bounds.size)
        )
    }

    override func magnify(with event: NSEvent) {
        guard interactive, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.magnify(with: event)
            return
        }
        moveCamera(
            camera.scaled(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil), in: bounds.size))
    }

    func update(
        selectedID: String?, preview: GraphTimeFilter? = nil, revealAction: UUID? = nil,
        clearHighlight: (() -> Void)? = nil
    ) {
        let highlightChanged = (self.clearHighlight == nil) != (clearHighlight == nil)
        self.clearHighlight = clearHighlight
        let newReveal = revealAction.map { $0 != self.revealAction } ?? false
        let selectionChanged = selectedID != self.selectedID
        let previewChanged = preview != self.preview
        if selectionChanged || previewChanged || newReveal { needsReveal = preview == nil && newReveal }
        guard selectionChanged || previewChanged || newReveal || highlightChanged else { return }
        if newReveal { self.revealAction = revealAction }
        if preview != self.preview {
            camera = viewport?.camera ?? camera
            clearDrag()
            viewport = nil
            hover = nil
            atlas = nil
            presentedLabels = 0
        }
        selectionIndex = selectedID.flatMap { id in renderer.scene.nodes.firstIndex { $0.id == id } }
            .flatMap { renderer.scene.isPlaced($0) ? $0 : nil }
        self.selectedID = selectedID
        self.preview = preview
        invalidateFrame()
    }

    private func revealSelection(in viewport: GraphCanvasViewport) {
        guard needsReveal, dragStart == nil, interactive, viewport.camera == camera, let selectionIndex else {
            return
        }
        guard admission.allowed else {
            dirty = true
            schedule()
            return
        }
        moveCamera(viewport.cameraRevealing(selectionIndex))
    }

    private var visible: Bool {
        onScreen && !isHiddenOrHasHiddenAncestor && bounds.width > 0 && bounds.height > 0
    }

    private static var increasesContrast: Bool {
        #if DEBUG
            if fixtureContrast { return true }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private var onScreen: Bool {
        #if DEBUG
            if !drawsFrames { return window != nil }
        #endif
        return window?.occlusionState.contains(.visible) == true
    }

    #if DEBUG
        /// False in a test without a display: nothing is submitted, and `presentForTesting` stands in for a presented
        /// frame, so accessibility and input run on the same state as after a real one. Set it before the view joins
        /// a window.
        var drawsFrames = true
        /// Draws the canvas as Increase Contrast does, for `make snapshots`.
        static var fixtureContrast = false
        /// A change is waiting to be drawn.
        var wantsFrame: Bool { dirty }

        func presentForTesting() {
            guard !drawsFrames, let surface, visible else { return }
            surface.frame = bounds
            let scene = renderer.scene
            let drawn = scene.visibility(
                selected: selectionIndex, emphasized: [focusedIndex, hover].compactMap { $0 }, in: renderer.snapshot)
            let presented = GraphCanvasViewport(
                points: scene.positions, size: bounds.size, camera: camera, ranked: renderer.ranked,
                overrides: movedPositions, drawn: drawn, fit: scene.fit(in: bounds.size))
            dirty = false
            presentedRevision = revision
            viewport = presented
            drawRowLabels(in: presented)
            revealSelection(in: presented)
        }
    #endif

    @objc private func invalidateFrame() {
        reportPause()
        clearEdge()
        revision += 1
        retriesLeft = 4
        cancelPresentationRetry()
        dirty = true
        schedule()
    }

    private func schedule() {
        #if DEBUG
            guard drawsFrames else { return }
        #endif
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
                let sequence = submittedFrames + 1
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
                let contrast = Self.increasesContrast
                var overrides = movedPositions
                if let dragNode, let tentative { overrides[dragNode] = tentative }
                let frame = try await renderer.encode(
                    source: GraphDrawableSource(layer: surface), size: size, selectedID: selectedID, preview: preview,
                    highlight: clearHighlight != nil, overrides: overrides, scale: scale, camera: camera,
                    focus: focusedIndex, hover: hover,
                    previous: atlas,
                    appearance: appearance, contrast: contrast
                ) { [weak self] hitMap, labels, count in
                    Task { @MainActor [weak self] in
                        guard let self, self.surface != nil, version == revision, visible, isCurrent() else { return }
                        guard sequence > lastPresentation else { return }
                        lastPresentation = sequence
                        atlas = labels
                        presentedLabels = count
                        viewport = hitMap
                        drawRowLabels(in: hitMap)
                        if sequence == submittedFrames {
                            presentedRevision = version
                            if let preview {
                                presentation?.previewPresented?(preview)
                            } else if !hasPreview() {
                                presentation?.presented()
                            }
                            cancelPresentationRetry()
                        }
                        presentedFrames += 1
                        revealSelection(in: hitMap)
                        #if DEBUG
                            if let measurement = hitMap.measurement {
                                if firstMeasurement == nil { firstMeasurement = measurement }
                                onMeasuredPresentation?(measurement)
                            }
                        #endif
                    }
                }
                guard !Task.isCancelled, self.surface === surface, visible, isCurrent(), version == revision else {
                    return
                }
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
                presentedRevision = nil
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
    let presentation: GraphPresentation
    let pausedChanged: (Bool) -> Void
    let renderer: GraphCanvasRenderer
    let admission: GraphCanvasAdmission
    let isCurrent: () -> Bool
    let preview: GraphTimeFilter?
    @Binding var selectedID: String?
    let failed: () -> Void

    var hasPreview: () -> Bool = { false }
    var commitWebPin: ((String, SIMD2<Double>?) -> Bool)? = nil
    var pinnedIDs: Set<String> = []
    var horizontalOnly = false
    var camera = GraphCamera()
    var cameraChanged: ((GraphCamera) -> Void)? = nil
    var revealAction: UUID? = nil
    var clearHighlight: (() -> Void)? = nil

    func makeNSView(context: Context) -> GraphCanvasView {
        let view = GraphCanvasView(
            renderer: renderer, admission: admission, isCurrent: isCurrent, select: { selectedID = $0 }, failed: failed,
            commitWebPin: commitWebPin, pinnedIDs: pinnedIDs)
        view.horizontalOnly = horizontalOnly
        view.camera = camera
        view.cameraChanged = cameraChanged
        presentation.view = view
        view.presentation = presentation
        view.pausedChanged = pausedChanged
        return view
    }

    func updateNSView(_ view: GraphCanvasView, context: Context) {
        view.hasPreview = hasPreview
        view.commitWebPin = commitWebPin
        view.update(
            selectedID: selectedID, preview: preview, revealAction: revealAction,
            clearHighlight: clearHighlight)
    }

    static func dismantleNSView(_ view: GraphCanvasView, coordinator: ()) { view.retire() }
}

nonisolated struct GraphFind: Equatable, Sendable {
    let presentationID: UUID
    let query: String

    init(_ text: String, presentationID: UUID) {
        self.presentationID = presentationID
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @concurrent func matches(
        in nodes: [GraphNodeSummary], aliases: [String: [String]] = [:],
        admit: @MainActor @Sendable () async throws -> Void
    ) async throws -> [GraphNodeSummary] {
        guard !query.isEmpty else { return [] }
        func containsQuery(_ name: String) -> Bool {
            name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var matches = [GraphNodeSummary]()
        for (index, node) in nodes.enumerated() {
            if index.isMultiple(of: 128) {
                try Task.checkCancellation()
                try await admit()
            }
            if containsQuery(node.title) || aliases[node.id]?.contains(where: containsQuery) == true {
                matches.append(node)
            }
        }
        return matches
    }

    func accepts(_ current: Self, isCurrent: Bool, hasPreview: Bool) -> Bool {
        !query.isEmpty && self == current && isCurrent && !hasPreview
    }
}

struct GraphBrowser: View {
    let result: GraphSectionModel.Content
    let model: GraphSectionModel
    let library: LibraryWindowModel
    let admission: GraphCanvasAdmission?
    let calendar: Calendar
    let layout: GraphCanvasScene.Layout
    /// Only the global Graph hides hubs. A local Graph already leaves them out of its rank, and its one possible
    /// hub is the item it was opened for.
    let hideHubs: Bool
    let preview: GraphTimeFilter?
    @Binding var showsCanvas: Bool
    @Binding var selectedID: String?
    let hasPreview: () -> Bool
    let isCurrent: () -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renderer: GraphCanvasRenderer?
    @State private var presentation = GraphPresentation()
    @State private var paused = false
    @State private var generation = 0
    @State private var settled = false

    private struct Request: Equatable {
        let active: Bool
        let reduced: Bool
        let generation: Int
        let hideHubs: Bool
    }

    private var solveRequest: Request {
        Request(
            active: showsCanvas && !guarded && !paused && preview == nil && isCurrent(),
            reduced: reduceMotion, generation: generation, hideHubs: hideHubs)
    }

    @State private var guarded = false
    @State private var unavailable = false

    @State private var search = ""
    @State private var found: (request: GraphFind, nodes: [GraphNodeSummary])?
    @State private var findSelection: (id: String, action: UUID)?

    // GraphSectionRoot keys this browser by the committed presentation.
    @State private var highlight: (id: String, neighbors: Set<String>)?

    private var highlighting: Bool {
        highlight != nil && highlight?.id == selectedID && isCurrent()
    }

    private var connectionButton: some View {
        let label = highlighting ? "Clear Highlight" : "Highlight Connections"
        let index = selectedID.flatMap { id in result.snapshot.nodes.firstIndex { $0.id == id } }
        let eligible = index.map { !result.snapshot.incidentEdges(at: $0).isEmpty } ?? false
        return Button(label, systemImage: highlighting ? "xmark.circle" : "link") {
            guard isCurrent(), !hasPreview(), let selectedID else { return }
            if highlighting {
                highlight = nil
            } else {
                let neighbors = result.snapshot.connectedIDs(to: selectedID)
                if !neighbors.isEmpty { highlight = (selectedID, neighbors) }
            }
        }
        .labelStyle(.iconOnly)
        .help(label)
        .disabled(!eligible)
    }

    private var request: GraphFind { GraphFind(search, presentationID: result.presentationID) }

    private func accepts(_ candidate: GraphFind) -> Bool {
        candidate.accepts(request, isCurrent: isCurrent(), hasPreview: hasPreview())
    }

    private var findBar: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Find in Graph", text: $search)
                connectionButton
                if !showsCanvas || admission == nil || unavailable {
                    listPin
                }
                if !search.isEmpty {
                    Button("Clear") { search = "" }
                }
            }
            .padding(HaloTokens.Spacing.sm)
            if let found, found.request == request {
                if found.nodes.isEmpty {
                    Text("No matching names").padding(HaloTokens.Spacing.sm)
                } else {
                    List(found.nodes, id: \.id) { node in
                        Button {
                            guard accepts(found.request) else { return }
                            selectedID = node.id
                            findSelection = (node.id, UUID())
                            search = ""
                        } label: {
                            HStack {
                                Text(node.title)
                                Spacer()
                                Text(node.kind.title)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxHeight: 160)
                    .accessibilityLabel("Matching names")
                }
            }
        }
        // Keep committed matches mounted during previews so brushing never resizes the canvas.
        .disabled(preview != nil)
        .task(id: preview == nil ? request : nil) { [request, admission] in
            guard accepts(request), found?.request != request else { return }
            guard
                let matches = try? await request.matches(
                    in: result.nodes, aliases: result.aliases,
                    admit: {
                        try await admission?.wait()
                    }), !Task.isCancelled, accepts(request)
            else { return }
            found = (request, matches)
        }
    }

    private var pinnedIDs: Set<String> {
        layout == .web ? Set(model.webPins.keys) : Set(model.strataPins.keys)
    }

    @State private var pinSelection: String?
    @State private var locating = false
    @State private var locate: String?

    private var listPin: some View {
        let pinned = selectedID.map { layout == .web ? model.webPins[$0] != nil : model.strataPins[$0] != nil } ?? false
        let label = pinned ? "Unpin Position" : "Pin Position"
        return Button(label, systemImage: pinned ? "pin.slash" : "pin") {
            guard let selectedID, isCurrent(), !hasPreview() else { return }
            if pinned {
                _ = commitPin(selectedID, nil)
            } else {
                locate = selectedID
            }
        }
        .labelStyle(.iconOnly)
        .help(label)
        .disabled(selectedID == nil || pinSelection != selectedID || locating || guarded)
        .task(id: preview == nil ? selectedID : nil) {
            pinSelection = nil
            guard let selectedID, isCurrent(), !hasPreview() else { return }
            do {
                try await model.restore(layout, content: result, selection: selectedID)
                if !Task.isCancelled, isCurrent(), !hasPreview() { pinSelection = selectedID }
            } catch {
                // Leave pin actions disabled for a retired or inaccessible selection.
            }
        }
        .task(id: locate) {
            guard let id = locate else { return }
            locating = true
            defer {
                locating = false
                locate = nil
            }
            var point = layout == .web ? model.webPositions[id] : model.strataPositions[id]
            if point == nil {
                guard (try? await model.restore(layout, content: result)) != nil else { return }
                let scene = try? await GraphCanvasScene.build(
                    snapshot: result.snapshot, calendar: calendar, presentationID: result.presentationID,
                    layout: layout, hubIDs: result.hubIDs, focusID: result.focusID, webPins: model.webPins,
                    webPositions: model.webPositions,
                    strataPins: model.strataPins, strataPositions: model.strataPositions,
                    wait: { [admission] in try await admission?.wait() })
                if let scene, let index = scene.nodes.firstIndex(where: { $0.id == id }) {
                    point = scene.positions[index]
                }
            }
            guard !Task.isCancelled, selectedID == id, let point else { return }
            _ = commitPin(id, point)
        }
    }

    private func commitPin(_ node: String, _ position: SIMD2<Double>?) -> Bool {
        guard isCurrent(), preview == nil, !hasPreview() else { return false }
        return model.savePin(
            layout, node: node, position: position, presentationID: result.presentationID,
            current: { isCurrent() && !hasPreview() },
            undo: { library.registerGraphIdentityUndo(changeSetID: $0, name: $1) })
    }

    /// Says what the canvas leaves out and where it is (D4). Nothing here is out of scope, so the list has it.
    private var presentationNote: String? {
        guard showsCanvas, settled, let scene = renderer?.scene else { return nil }
        if hideHubs, let selectedID, result.hubIDs.contains(selectedID) {
            return String(localized: "The selected item is a hidden hub.")
        }
        let more = scene.strata?.more.values.reduce(0, +) ?? 0
        guard more > 0 else { return nil }
        return more == 1
            ? String(localized: "1 more item is not drawn. Find it by name, or show the list.")
            : String(localized: "\(more) more items are not drawn. Find one by name, or show the list.")
    }

    private func noteBar(_ note: String) -> some View {
        HStack {
            Text(note).foregroundStyle(HaloTokens.Color.ink2.color)
            Button("Show List") {
                guard isCurrent(), !hasPreview() else { return }
                showsCanvas = false
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .padding(.bottom, HaloTokens.Spacing.sm)
        .disabled(preview != nil)
    }

    private func canvasSurface(renderer: GraphCanvasRenderer, admission: GraphCanvasAdmission) -> GraphCanvasSurface {
        let revealAction = findSelection.flatMap { $0.id == selectedID ? $0.action : nil }
        return GraphCanvasSurface(
            presentation: presentation,
            pausedChanged: { value in
                guard !settled else { return }
                paused = value
                // A brief pause can cancel the drawable wait before SwiftUI observes the pause.
                generation += 1
            },
            renderer: renderer, admission: admission, isCurrent: isCurrent, preview: preview,
            selectedID: $selectedID, failed: fallback, hasPreview: hasPreview,
            commitWebPin: commitPin, pinnedIDs: pinnedIDs, horizontalOnly: layout == .strata,
            camera: model.cameras[layout] ?? GraphCamera(), cameraChanged: { model.cameras[layout] = $0 },
            revealAction: revealAction, clearHighlight: highlighting ? { highlight = nil } : nil)
    }

    var body: some View {
        let request = solveRequest
        return VStack(spacing: 0) {
            if isCurrent() {
                findBar
                if model.pinFailed { Text("Couldn’t save the graph position. Try again.") }
                if let note = presentationNote { noteBar(note) }
            }
            if showsCanvas, settled || !reduceMotion, let renderer, let admission {
                ZStack(alignment: .topLeading) {
                    canvasSurface(renderer: renderer, admission: admission)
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
                    ScrollViewReader { proxy in
                        let neighbors = highlighting && preview == nil ? highlight?.neighbors : nil
                        List(result.nodes, id: \.id, selection: $selectedID) { node in
                            HStack {
                                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                                    Text(node.title).haloTextStyle(HaloTokens.Typography.body)
                                    Text(node.kind.title).foregroundStyle(HaloTokens.Color.ink2.color)
                                }
                                Spacer()
                                if neighbors?.contains(node.id) == true {
                                    Image(systemName: "link")
                                        .accessibilityLabel("Connected to selection")
                                }
                            }
                            .tag(node.id)
                        }
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Graph as list")
                        .onChange(of: findSelection?.action, initial: true) { _, _ in
                            guard let id = findSelection?.id, id == selectedID else { return }
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
        .onChange(of: selectedID) { _, _ in highlight = nil }
        .onChange(of: isCurrent()) { _, current in
            if !current { highlight = nil }
        }
        .task {
            guard let admission else { return }
            let changes = admission.resources.guardChanges()
            guarded = admission.resources.isGuardHeld
            for await held in changes { guarded = held }
        }
        .onChange(of: showsCanvas && !reduceMotion) { _, visible in
            if !visible {
                paused = false
                if !settled { renderer = nil }
                generation += 1
            }
        }
        .task(id: request) { await solve(request) }
    }

    private func solve(_ request: Request) async {
        guard request.active, !settled, let admission else { return }
        unavailable = false
        let previous = layout == .strata ? model.previous : nil
        let progress: (@Sendable (GraphCanvasScene) async throws -> Void)?
        if !request.reduced, renderer == nil, previous == nil {
            progress = { frame in
                try await publish(frame, request: request, admission: admission, final: false)
            }
        } else {
            progress = nil
        }
        do {
            try await admission.wait()
            if renderer != nil, !request.reduced {
                try await presentation.waitForFrame()
                try await admission.wait()
            }
            guard request == solveRequest, isCurrent(), !hasPreview() else { return }
            try await model.restore(layout, content: result)
            guard request == solveRequest, isCurrent(), !hasPreview() else { return }
            let scene = try await GraphCanvasScene.build(
                snapshot: result.snapshot, calendar: calendar, presentationID: result.presentationID,
                layout: layout, previous: previous, hubIDs: result.hubIDs, hideHubs: hideHubs,
                focusID: result.focusID, webPins: model.webPins, webPositions: model.webPositions,
                strataPins: model.strataPins, strataPositions: model.strataPositions, onProgress: progress,
                wait: admission.layoutWait)
            try await publish(scene, request: request, admission: admission, final: true)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, request == solveRequest, isCurrent(), !hasPreview() { fallback() }
        }
    }

    private func publish(
        _ scene: GraphCanvasScene, request: Request, admission: GraphCanvasAdmission, final: Bool
    ) async throws {
        try await admission.wait()
        guard request == solveRequest, isCurrent(), !hasPreview() else { throw CancellationError() }
        let candidate: GraphCanvasRenderer
        // A pin placed while the layout settles can change which items a dense band keeps.
        if let renderer, renderer.scene.presentation == scene.presentation {
            candidate = renderer.replacingGeometry(scene)
        } else {
            candidate = try await GraphCanvasRenderer(scene: scene, snapshot: result.snapshot)
        }
        try await admission.wait()
        guard !Task.isCancelled, request == solveRequest, isCurrent(), !hasPreview(),
            scene.presentationID == result.presentationID, final || !request.reduced
        else { throw CancellationError() }
        if renderer != nil {
            guard let view = presentation.view else { throw CancellationError() }
            try view.replaceGeometry(candidate)
        }
        renderer = candidate
        if final {
            model.remember(scene)
            model.saveSettled(scene) { isCurrent() && !hasPreview() && showsCanvas }
            settled = true
        } else {
            try await presentation.waitForFrame()
            try await admission.wait()
            guard request == solveRequest, isCurrent(), !hasPreview() else { throw CancellationError() }
        }
    }

    private func fallback() {
        paused = false
        settled = false
        renderer = nil
        unavailable = true
        showsCanvas = false
    }
}

nonisolated private final class GraphNodeElement: NSAccessibilityElement, NSAccessibilityElementProtocol {
    init(index: Int, canvas: GraphCanvasView) {
        self.index = index
        self.canvas = canvas
        super.init()
    }
    weak var canvas: GraphCanvasView?
    nonisolated let index: Int
    nonisolated override func accessibilityIdentifier() -> String { "graph.node.\(index)" }

    nonisolated override func accessibilityLabel() -> String? {
        MainActor.assumeIsolated { [canvas, index] in
            guard let node = canvas?.node(for: index) else { return nil }
            return node.title + ", " + node.kind.title
        }
    }

    nonisolated override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [canvas, index] in canvas?.nodeFrame(index) ?? .zero }
    }
    nonisolated override func isAccessibilitySelected() -> Bool {
        MainActor.assumeIsolated { [canvas, index] in canvas?.node(for: index) != nil && canvas?.selectionIndex == index
        }
    }
    nonisolated override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let element = ObjectIdentifier(self)
        let action = MainActor.assumeIsolated { [canvas, index] in
            canvas?.exposes(index, element: element) == true ? canvas?.pinAction(index) : nil
        }
        guard let action else { return [] }
        return [
            NSAccessibilityCustomAction(name: action.rawValue) { [weak self, weak canvas, index] in
                guard let self else { return false }
                return withExtendedLifetime(self) {
                    MainActor.assumeIsolated { [canvas] in
                        guard let canvas, canvas.exposes(index, element: element) else { return false }
                        return canvas.performPin(action, at: index)
                    }
                }
            }
        ]
    }

    nonisolated override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [canvas, index] in canvas?.press(index) ?? false }
    }
    nonisolated override func setAccessibilityFocused(_ focused: Bool) {
        super.setAccessibilityFocused(focused)
        MainActor.assumeIsolated { [canvas, index] in canvas?.focus(index, active: focused) }
    }
}

extension GraphCanvasView: @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(_ rotor: NSAccessibilityCustomRotor, resultFor parameters: NSAccessibilityCustomRotor.SearchParameters)
        -> NSAccessibilityCustomRotor.ItemResult?
    {
        let targets = (accessibilityChildren() as? [GraphNodeElement] ?? []).filter {
            guard let node = node(for: $0.index), node.kind.title == rotor.label else { return false }
            return parameters.filterString.isEmpty
                || node.title.localizedCaseInsensitiveContains(parameters.filterString)
        }
        let index = targets.firstIndex { $0 === parameters.currentItem?.targetElement }
        let next = parameters.searchDirection == .next ? (index ?? -1) + 1 : (index ?? targets.count) - 1
        guard targets.indices.contains(next) else { return nil }
        return NSAccessibilityCustomRotor.ItemResult(targetElement: targets[next])
    }
}

extension GraphNodeSummary.Kind {
    /// The word the rest of the app uses.
    var title: String { self == .organization ? "Company" : rawValue.capitalized }
}
