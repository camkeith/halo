import AppKit
import HaloCore
import HaloData
import HaloModels
import Metal
import QuartzCore
import Testing

@testable import Halo

@Suite @MainActor struct GraphCanvasHostedTests {
    @Test func edgeHoverUsesClippedSegmentsAndReportsAmbiguity() async throws {
        let size = CGSize(width: 232, height: 232)
        let center = CGPoint(x: 116, y: 116)
        let viewport = GraphCanvasViewport(
            points: [SIMD2(-1, 0), SIMD2(1, 0), SIMD2(0, -1), SIMD2(0, 1)], size: size,
            camera: GraphCamera().scaled(by: 2, at: center, in: size))
        let edges = [(0, 1), (2, 3), (0, 0)].map { source, target in
            GraphSnapshot.Edge(
                id: "\(source)-\(target)", source: source, target: target, layer: .authored,
                predicate: .linksTo, status: .accepted)
        }
        #expect(!viewport.contains(0))
        #expect(!viewport.contains(1))
        let crossing = try await viewport.edgeHit(at: center, edges: edges, wait: {})
        #expect(crossing == .nearby(2))
        let horizontal = try await viewport.edgeHit(at: CGPoint(x: 119, y: 116), edges: edges, wait: {})
        #expect(horizontal == .single(0))
        let miss = try await viewport.edgeHit(at: CGPoint(x: 126, y: 126), edges: edges, wait: {})
        #expect(miss == nil)
        let degenerate = try await viewport.edgeHit(at: viewport.point(at: 0), edges: [edges[2]], wait: {})
        #expect(degenerate == nil)
    }

    @Test func geometryReplacementPreservesAdjustedWorldAnchorAndLeavesFitAutomatic() {
        let size = CGSize(width: 432, height: 332)
        let old: [SIMD2<Double>] = [.zero, SIMD2(-2, -1), SIMD2(2, 1)]
        let new: [SIMD2<Double>] = [.zero, SIMD2(-2, -3), SIMD2(4, 1)]
        let before = GraphFit(old, size: size)
        let after = GraphFit(new, size: size)
        let fit = GraphCamera()
        #expect(fit.refitted(from: before, to: after, in: size) == fit)
        let camera = fit.scaled(by: 2, at: CGPoint(x: 180, y: 180), in: size)
        let adjusted = camera.refitted(from: before, to: after, in: size)
        let seed = GraphCanvasViewport(points: old, size: size, camera: camera)
        let settled = GraphCanvasViewport(points: new, size: size, camera: adjusted)
        #expect(abs(seed.pointsPerUnit - settled.pointsPerUnit) < 0.001)
        #expect(abs(seed.point(at: 0).x - settled.point(at: 0).x) < 0.001)
        #expect(abs(seed.point(at: 0).y - settled.point(at: 0).y) < 0.001)
    }

    @Test func cameraAnchorsZoomClampsMotionAndRanksOnlyVisibleNodes() {
        let size = CGSize(width: 400, height: 300)
        let points: [SIMD2<Double>] = [SIMD2(-1, 0), SIMD2(1, 0), SIMD2(0, 0)]
        let fit = GraphCanvasViewport(points: points, size: size, ranked: [0, 1, 2])
        let anchor = fit.point(at: 0)
        let zoomed = fit.camera.scaled(by: 2, at: anchor, in: size)
        let viewport = GraphCanvasViewport(points: points, size: size, camera: zoomed, ranked: [1, 2, 0])
        #expect(abs(viewport.point(at: 0).x - anchor.x) < 0.001)
        #expect(viewport.visibleRanks == [2, 0])
        let moved = GraphCanvasViewport(
            points: points, size: size, camera: zoomed, overrides: [0: SIMD2(-0.9, 0)])
        #expect(moved.point(at: 2) == viewport.point(at: 2))
        #expect(abs(moved.point(at: 0).x - anchor.x - 0.1 * viewport.pointsPerUnit) < 0.001)
        #expect(moved.hit(at: moved.point(at: 0)) == 0)
        #expect(viewport.hit(at: viewport.point(at: 1)) == nil)
        #expect(viewport.cameraRevealing(0) == zoomed)
        let revealed = viewport.cameraRevealing(1)
        let reframed = GraphCanvasViewport(points: points, size: size, camera: revealed)
        #expect(revealed.zoom == zoomed.zoom)
        #expect(reframed.contains(1))
        #expect(abs(reframed.point(at: 1).x - size.width / 2) < 0.001)
        let pin = [1: SIMD2<Double>(10, 0)]
        let resized = CGSize(width: 1_200, height: 1_200)
        let enlarged = GraphCamera().scaled(by: 4, at: CGPoint(x: 600, y: 600), in: resized)
        let farPin = GraphCanvasViewport(points: points, size: resized, camera: enlarged, overrides: pin)
        #expect(!farPin.contains(1))
        let shifted = farPin.cameraRevealing(1)
        #expect(shifted.zoom == enlarged.zoom)
        #expect(GraphCanvasViewport(points: points, size: resized, camera: shifted, overrides: pin).contains(1))
        #expect(shifted.moved(by: .zero, in: resized) == shifted)
        #expect(zoomed.scaled(by: 100, at: anchor, in: size).zoom == 8)
        #expect(zoomed.scaled(by: 0.01, at: anchor, in: size).zoom == 0.5)
        let delta = CGPoint(x: 1_000_000, y: -1_000_000)
        let bounded = zoomed.moved(by: delta, in: size)
        #expect(bounded.moved(by: delta, in: size) == bounded)
        #expect(zoomed.scaled(by: .nan, at: anchor, in: size) == zoomed)
    }

    @Test func selectedAndFocusedNodesRemainWithinTheCanvasLimit() {
        let order = GraphCanvasView.exposedIndices(ranked: Array(0...201), selection: 200, focus: 201)
        #expect(order == Array(0..<198) + [200, 201])
        #expect(
            GraphCanvasView.exposedIndices(ranked: Array(0...201), selection: 199, focus: 200)
                == Array(0..<198) + [199, 200])
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["HALO_GRAPH_GPU_TESTS"] == "1"),
        .timeLimit(.minutes(1))
    )
    func rendersScopedEvidenceOnlyAfterDictationReleasesAndRetiresItsSurface() async throws {
        try await exerciseCanvas(web: false)
        try await exerciseCanvas(web: true)
    }

    private func exerciseCanvas(web: Bool) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let target = try await store.createNote(title: "Plan", body: "Outline", at: time)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]]", at: time)
        let scope = GraphEvidenceScope(notes: .only([target, source]), meetings: .only([]))
        let snapshot = try await GraphStore(store: store).load(scope: scope, time: .asOf(time))
        let scene = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: UUID(), layout: web ? .web : .strata)
        try #require(scene.edges.count == 1)

        let seed = GraphCanvasScene(
            presentationID: scene.presentationID, nodes: scene.nodes, positions: Array(scene.positions.reversed()),
            edges: scene.edges)
        let renderer = try await GraphCanvasRenderer(scene: seed, snapshot: snapshot)
        let settledRenderer = renderer.replacingGeometry(scene)
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let session = UUID()
        gate.keyDown(session)
        let resources = GuardResources()
        var chosen: String?
        var current = true
        var pins: [(String, SIMD2<Double>)] = []
        var unpins: [String] = []
        let pin: (String, SIMD2<Double>?) -> Bool = { node, point in
            guard let point else {
                unpins.append(node)
                return true
            }
            pins.append((node, point))
            return true
        }
        let view = GraphCanvasView(
            renderer: renderer, admission: GraphCanvasAdmission(gate: gate, resources: resources),
            isCurrent: { current }, select: { chosen = $0 },
            failed: { Issue.record("The Graph canvas failed to draw") }, commitWebPin: web ? pin : nil,
            pinnedIDs: web ? [scene.nodes[renderer.ranked[1]].id] : [])
        let presentation = GraphPresentation()
        view.presentation = presentation
        presentation.view = view
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 380), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            view.retire()
            window.close()
        }
        window.center()
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.orderFrontRegardless()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isKeyWindow && window.occlusionState.contains(.visible) }
        let surface = try #require(view.surface)
        #expect(surface.superlayer === view.layer)
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.submittedFrames == 0)
        #expect(throws: CancellationError.self) { try view.replaceGeometry(settledRenderer) }

        let receipt = Task { try await presentation.waitForFrame() }
        defer { receipt.cancel() }
        gate.settled(session)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(1))
        try await waitUntil { view.submittedFrames > 0 }
        try #require(view.submittedFrames > 0)
        try await waitUntil(timeout: waitLimit(.seconds(10))) { view.presentedFrames > 0 && view.viewport != nil }
        try await receipt.value
        let first = view.presentedFrames
        let seedPoint = try #require(view.viewport?.point(at: 0))
        view.update(selectedID: scene.nodes[0].id)
        current = false
        #expect(throws: CancellationError.self) { try view.replaceGeometry(settledRenderer) }
        current = true
        try view.replaceGeometry(settledRenderer)
        #expect(view.viewport == nil)
        #expect(view.surface === surface)
        #expect(view.selectionIndex == 0)
        view.update(selectedID: nil)
        try await waitUntil(timeout: waitLimit(.seconds(10))) { view.presentedFrames > first && view.viewport != nil }
        #expect(surface.superlayer === view.layer)
        let viewport = try #require(view.viewport)
        #expect(viewport.point(at: 0) != seedPoint)
        #expect(viewport.hit(at: seedPoint) == 1)
        #expect(viewport.hit(at: viewport.point(at: 0)) == 0)
        let edge = scene.edges[0]
        let sourcePoint = viewport.point(at: edge.source)
        let targetPoint = viewport.point(at: edge.target)
        let middle = CGPoint(x: (sourcePoint.x + targetPoint.x) / 2, y: (sourcePoint.y + targetPoint.y) / 2)
        let overEdge = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: view.convert(middle, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))
        func edgeCaption() -> String? {
            (view.layer?.sublayers ?? []).flatMap { $0.sublayers ?? [] }
                .compactMap { ($0 as? CATextLayer)?.string as? NSAttributedString }
                .first?.string
        }
        view.mouseMoved(with: overEdge)
        try await waitUntil { edgeCaption()?.contains("Journal · links to · Plan") == true }
        view.mouseExited(with: overEdge)
        #expect(edgeCaption() == nil)
        let atlas = try #require(view.atlas)
        #expect(atlas.scope == scene.presentationID)
        #expect(view.presentedLabels > 0)
        let tile = try #require(atlas.tiles[atlas.rows[0]])
        try #require(!tile.pixels.isEmpty)
        #expect(tile.pixels.contains { $0 > 0 })
        var pixels = [UInt8](repeating: 0, count: tile.pixels.count)
        atlas.texture.getBytes(
            &pixels, bytesPerRow: tile.width,
            from: MTLRegionMake2D(0, 0, tile.width, tile.height), mipmapLevel: 0)
        #expect(pixels == tile.pixels)
        let replacement = GraphCanvasScene(
            presentationID: UUID(), nodes: scene.nodes, positions: scene.positions, edges: scene.edges)
        let fresh = try GraphLabelAtlas.prepare(
            scene: replacement, order: atlas.rows, scale: atlas.scale, device: renderer.device, previous: atlas)
        #expect(fresh.texture !== atlas.texture)
        let idleSubmissions = view.submittedFrames
        try await Task.sleep(for: .milliseconds(200))
        #expect(view.submittedFrames == idleSubmissions)

        if !web {
            // Read in the light appearance, as a text layer of a light app would draw it in a dark window.
            func monthBrightness() -> CGFloat? {
                let title = view.rowLabels.first?.string as? NSAttributedString
                guard let title, title.length > 0,
                    let color = title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                else { return nil }
                var brightness: CGFloat?
                NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                    brightness = color.usingColorSpace(.sRGB)?.brightnessComponent
                }
                return brightness
            }
            window.appearance = NSAppearance(named: .darkAqua)
            try await waitUntil { (monthBrightness() ?? 0) > 0.5 }
            window.appearance = NSAppearance(named: .aqua)
            try await waitUntil { (monthBrightness() ?? 1) < 0.5 }
        }

        let buttons = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        try #require(buttons.count == 2)
        let button = buttons[0]
        if web {
            #expect(button.accessibilityCustomActions()?.first?.name == "Pin Position")
            #expect(buttons[1].accessibilityCustomActions()?.first?.name == "Unpin Position")
            #expect(view.accessibilityHelp()?.contains("Press P") == true)
        } else {
            #expect(button.accessibilityCustomActions()?.isEmpty == true)
            #expect(view.accessibilityHelp()?.contains("Press P") == false)
        }
        #expect(button.accessibilityLabel()?.contains("Note") == true)
        #expect(view.accessibilityCustomRotors().map(\.label) == ["Note"])
        #expect(button.accessibilityPerformPress())
        #expect(chosen == scene.nodes[renderer.ranked[0]].id)
        view.update(selectedID: chosen)
        #expect(button.isAccessibilitySelected())
        try #require(window.makeFirstResponder(view))
        let cameraBeforeHighlight = view.viewport?.camera
        var highlightCleared = false
        view.update(selectedID: chosen, clearHighlight: { highlightCleared = true })
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            ))
        view.keyDown(with: escape)
        #expect(highlightCleared)
        view.update(selectedID: chosen)
        #expect(button.isAccessibilitySelected())
        #expect(view.viewport?.camera == cameraBeforeHighlight)
        let arrow = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124))
        view.keyDown(with: arrow)
        #expect(chosen == scene.nodes[renderer.ranked[1]].id)
        window.setContentSize(NSSize(width: 610, height: 410))
        try await waitUntil { view.viewport?.size == view.bounds.size }
        let refreshed = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(refreshed.first === button)
        let point = try #require(view.viewport?.point(at: renderer.ranked[0]))
        let center = window.convertPoint(toScreen: view.convert(point, to: nil))
        #expect(button.accessibilityFrame().contains(center))
        #expect(view.atlas?.texture === atlas.texture)
        func key(_ text: String) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: text,
                    charactersIgnoringModifiers: text,
                    isARepeat: false, keyCode: text == "0" ? 29 : (text == "p" ? 35 : 24)))
        }
        func mouse(_ type: NSEvent.EventType, _ location: CGPoint) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: view.convert(location, to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1))
        }
        let zoom = try key("=")
        let reset = try key("0")
        view.keyDown(with: zoom)
        view.keyDown(with: zoom)
        try await waitUntil { view.viewport?.camera.zoom == 1.5625 }
        #expect(button.accessibilityFrame().contains(center))
        let shifted = CGPoint(x: point.x + (point.x < view.bounds.midX ? 10 : -10), y: point.y + 4)
        let beforeDrag = try #require(view.viewport)
        chosen = nil
        view.mouseDown(with: try mouse(.leftMouseDown, point))
        view.mouseDragged(with: try mouse(.leftMouseDragged, shifted))
        if web {
            try await waitUntil {
                guard let draft = view.viewport?.point(at: renderer.ranked[0]) else { return false }
                return hypot(draft.x - shifted.x, draft.y - shifted.y) < 0.001
            }
        }
        #expect(pins.isEmpty)
        view.mouseUp(with: try mouse(.leftMouseUp, shifted))
        try await waitUntil {
            guard let hitMap = view.viewport else { return false }
            return abs(hitMap.point(at: renderer.ranked[0]).x - shifted.x) < 0.001
        }
        if web {
            try #require(pins.count == 1)
            let index = renderer.ranked[0]
            #expect(pins[0].0 == scene.nodes[index].id)
            let delta = SIMD2<Double>(shifted.x - point.x, shifted.y - point.y)
            let expected = scene.positions[index] + delta / beforeDrag.pointsPerUnit
            #expect(abs(pins[0].1.x - expected.x) < 0.0001)
            #expect(abs(pins[0].1.y - expected.y) < 0.0001)
            #expect(view.viewport?.camera == beforeDrag.camera)
            let other = renderer.ranked[1]
            #expect(view.viewport?.point(at: other) == beforeDrag.point(at: other))
            view.mouseDown(with: try mouse(.leftMouseDown, shifted))
            view.mouseDragged(with: try mouse(.leftMouseDragged, point))
            current = false
            view.mouseUp(with: try mouse(.leftMouseUp, point))
            current = true
            #expect(pins.count == 1)
        } else {
            #expect(view.viewport?.camera != beforeDrag.camera)
        }
        #expect(chosen == nil)
        #expect(view.viewport?.hit(at: shifted) == renderer.ranked[0])
        let shiftedCenter = window.convertPoint(toScreen: view.convert(shifted, to: nil))
        #expect(button.accessibilityFrame().contains(shiftedCenter))
        view.mouseDown(with: try mouse(.leftMouseDown, shifted))
        view.mouseUp(with: try mouse(.leftMouseUp, shifted))
        #expect(chosen == scene.nodes[renderer.ranked[0]].id)
        var retained: NSAccessibilityCustomAction?
        if web {
            let unpin = try #require(button.accessibilityCustomActions()?.first)
            #expect(unpin.name == "Unpin Position")
            current = false
            #expect(unpin.handler?() == false)
            current = true
            try #require(window.makeFirstResponder(view))
            view.keyDown(with: try key("p"))
            #expect(unpins == [scene.nodes[renderer.ranked[0]].id])
            #expect(unpin.handler?() == false)
            #expect(view.viewport?.hit(at: shifted) == renderer.ranked[0])
            let pinAction = try #require(button.accessibilityCustomActions()?.first)
            #expect(pinAction.name == "Pin Position")
            #expect(pinAction.handler?() == true)
            #expect(pinAction.handler?() == false)
            try #require(pins.count == 2)
            #expect(pins[0].1 == pins[1].1)
            retained = try #require(button.accessibilityCustomActions()?.first)
        }
        #if DEBUG
            let size = view.bounds.size
            let panned = GraphCamera()
                .scaled(by: 4, at: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
                .moved(by: CGPoint(x: size.width * 3, y: 0), in: size)
            view.requestMeasuredCamera(panned)
            try await waitUntil { view.viewport?.camera == panned }
            let pannedViewport = try #require(view.viewport)
            let offscreen = try #require(renderer.ranked.first { !pannedViewport.contains($0) })
            let nodeID = scene.nodes[offscreen].id
            let reveal = UUID()
            view.update(selectedID: nodeID, revealAction: reveal)
            try await waitUntil { view.viewport?.contains(offscreen) == true }
            view.requestMeasuredCamera(panned)
            try await waitUntil { view.viewport?.camera == panned }
            let pannedFrames = view.submittedFrames
            view.update(selectedID: nodeID, revealAction: reveal)
            try await Task.sleep(for: .milliseconds(80))
            #expect(view.submittedFrames == pannedFrames)
            #expect(view.viewport?.contains(offscreen) == false)

            let held = UUID()
            gate.keyDown(held)
            view.update(selectedID: nodeID, revealAction: UUID())
            try await Task.sleep(for: .milliseconds(60))
            #expect(view.submittedFrames == pannedFrames)
            #expect(view.viewport?.contains(offscreen) == false)
            gate.settled(held)
            try await waitUntil { clock.sleepers == 1 }
            clock.advance(by: .seconds(1))
            try await waitUntil { view.viewport?.contains(offscreen) == true }
        #endif
        view.keyDown(with: reset)
        try await waitUntil { view.viewport?.camera == GraphCamera() }
        let settledFrames = view.submittedFrames
        try await Task.sleep(for: .milliseconds(150))
        #expect(view.submittedFrames == settledFrames)
        let start = try #require(view.viewport?.point(at: renderer.ranked[0]))
        let end = CGPoint(x: start.x + 5, y: start.y)
        view.mouseDown(with: try mouse(.leftMouseDown, start))
        view.mouseDragged(with: try mouse(.leftMouseDragged, end))
        view.update(selectedID: chosen, preview: .asOf(time))
        view.mouseUp(with: try mouse(.leftMouseUp, end))
        #expect(pins.count == (web ? 2 : 0))
        if web { #expect(retained?.handler?() == false) }
        try await waitUntil { view.viewport != nil }
        #expect(view.presentedLabels == 0)
        #expect(!view.acceptsFirstResponder)
        #expect(view.viewport?.camera == GraphCamera())
        #expect(view.atlas == nil)
        view.update(selectedID: chosen)
        try await waitUntil { view.presentedLabels > 0 }
        let beforeGuard = view.submittedFrames
        let nextSession = UUID()
        gate.keyDown(nextSession)
        try #require(window.makeFirstResponder(view))
        if web {
            view.keyDown(with: try key("p"))
            #expect(retained?.handler?() == false)
            #expect(unpins.count == 1)
        }
        view.keyDown(with: zoom)
        try await Task.sleep(for: .milliseconds(60))
        #expect(view.viewport?.camera == GraphCamera())
        #expect(view.submittedFrames == beforeGuard)
        view.update(selectedID: chosen, preview: .asOf(time))
        #expect(view.accessibilityChildren()?.isEmpty == true)
        #expect(!button.accessibilityPerformPress())
        #expect(button.accessibilityLabel() == nil)
        view.retire()
        if web { #expect(retained?.handler?() == false) }
        #expect(!button.accessibilityPerformPress())
        #expect(button.accessibilityLabel() == nil)
        #expect(view.atlas == nil)
        #expect(view.surface == nil)
        #expect(surface.superlayer == nil)
        #expect(view.viewport == nil)
        gate.settled(nextSession)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(1))
        try await waitUntil { !gate.isHeld }
        #expect(view.submittedFrames == beforeGuard)
    }

    private final class GuardResources: LanguageModelInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
        var isGuardHeld: Bool { false }
        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { _ in } }
    }
}
