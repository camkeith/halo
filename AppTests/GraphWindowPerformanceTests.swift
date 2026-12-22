#if DEBUG
    import AppKit
    import ApplicationServices
    import CryptoKit
    import HaloCore
    import HaloModels
    import HaloUI
    import Metal
    import QuartzCore
    import Testing

    @testable import Halo
    @testable import HaloData

    /// Opt in with TEST_RUNNER_HALO_GRAPH_WINDOW_PERF=diagnostic and TEST_RUNNER_HALO_GRAPH_GPU_TESTS=1.
    /// Set the same window flag to persistedCold for one database-reopened Strata sample.
    /// Use an optimized Debug test host on an idle 120 Hz display, outside CI.
    @MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_GRAPH_WINDOW_PERF"] != nil))
    struct GraphWindowPerformanceTests {
        private typealias Sample = GraphCanvasViewport.Measurement

        /// Six months of notes, each row drawing at most its cap, and one selected item past it (add-graph-view
        /// O2). Only Web shows all 20,000, so the pan, zoom and filter arms run there and the Strata arms measure
        /// what Strata draws.
        private static let strataLimit = 6 * GraphLayout.bandLimit + 1

        @Test(.timeLimit(.minutes(30)))
        func scopedCanvas() async throws {
            let process = ProcessInfo.processInfo
            let env = process.environment
            try #require(env["HALO_GRAPH_GPU_TESTS"] == "1" && env["CI"] == nil, "Local GPU runs only")
            try #require(
                ["diagnostic", "persistedCold"].contains(env["HALO_GRAPH_WINDOW_PERF"] ?? ""),
                "Choose diagnostic or persistedCold"
            )
            try #require(
                AXIsProcessTrusted(), "Accessibility access is required to operate the actual Graph time strip")
            let fixture = try await LibraryTestStore()
            defer { fixture.remove() }
            let start = Date(timeIntervalSince1970: 1_767_225_600)
            let range = DateInterval(start: start, duration: 180 * 86_400)
            let digest = try await Self.seed(fixture.store, start: start)
            let cold = env["HALO_GRAPH_WINDOW_PERF"] == "persistedCold"
            try await exercise(fixture.store, range: range, digest: digest, prepare: cold, persisted: false)
            if cold {
                await fixture.store.close()
                try await fixture.store.open()
                try await exercise(fixture.store, range: range, digest: digest, prepare: false, persisted: true)
            }
        }

        private func exercise(
            _ store: LocalStore, range: DateInterval, digest: String, prepare: Bool, persisted: Bool
        ) async throws {
            let process = ProcessInfo.processInfo
            let device = try #require(MTLCreateSystemDefaultDevice())
            let start = range.start
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let registry = LibrarySectionRegistry(
                shipped: LibrarySectionRegistry.shipping.shipped.union([.notes, .graph]))
            let library = LibraryWindowModel(
                store: store, registry: registry, defaults: LibraryTestStore.defaults())
            library.state.calendar = calendar
            library.state.lens.range = range
            await library.storeOpened()
            let controller = MainWindowController(
                model: library, graphStore: store,
                graphAdmission: GraphCanvasAdmission(gate: NotesWorkGate(), resources: Resources()))
            defer { withExtendedLifetime(controller) { controller.window.close() } }
            let window = controller.window
            let identifier = "graph-window-perf-\(UUID())"
            window.setAccessibilityIdentifier(identifier)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try await waitUntil { window.isKeyWindow }
            let screen = try #require(window.screen)
            try #require(screen.maximumFramesPerSecond >= 120, "A 120 Hz key window is required")
            print(
                "graph-window diagnostic fixtureSHA256=\(digest) device=\(device.name) ram=\(process.physicalMemory) "
                    + "os=\(process.operatingSystemVersionString) thermal=\(process.thermalState.rawValue) "
                    + "lowPower=\(process.isLowPowerModeEnabled) scale=\(window.backingScaleFactor) hz=\(screen.maximumFramesPerSecond) "
                    + "qualification=NO singleSample=true")
            let opened = CACurrentMediaTime()
            library.state.select(.section(.graph))
            let strata = try await mounted(window) { _ in true }
            let initial = try #require(strata.firstMeasurement)
            try #require(initial.presented > opened && !initial.preview)
            try #require((1..<Self.strataLimit).contains(initial.nodes) && initial.labels > 0)
            let restored = try #require(
                GraphSectionModel.measuredStrataRows(store: store, scope: initial.scope, checkpoint: false))
            try #require(restored == (persisted ? initial.nodes : 0))
            let milliseconds = (initial.presented - opened) * 1_000
            if persisted {
                print("graph-window persistedColdMS=\(milliseconds) restored=\(restored) labels=\(initial.labels)")
                return
            }
            print("graph-window noPositionsMS=\(milliseconds)")
            // The first picture arrives while the layout settles. Its positions are saved once it has.
            try await waitUntil(timeout: .seconds(300)) {
                GraphSectionModel.measuredStrataRows(store: store, scope: initial.scope, checkpoint: true)
                    == initial.nodes
            }
            print("graph-window settledAndSavedMS=\((CACurrentMediaTime() - opened) * 1_000)")
            if prepare {
                print("graph-window checkpointRows=\(initial.nodes) scope=\(initial.scope)")
                return
            }
            let settings = try #require(GraphWindowSettings.latest)
            let switched = CACurrentMediaTime()
            settings.layoutChosen = true
            settings.layout = .web
            let canvas = try await mounted(window) { $0.nodes == 20_000 }
            let web = try #require(canvas.firstMeasurement)
            try #require(web.scope == initial.scope && web.edges == 50_000 && web.labels > 0)
            print("graph-window webFirstMS=\((web.presented - switched) * 1_000)")
            try await waitUntil(timeout: .seconds(300)) {
                GraphSectionModel.measuredWebRows(store: store, scope: initial.scope) == 20_000
            }
            print("graph-window webSettledAndSavedMS=\((CACurrentMediaTime() - switched) * 1_000)")
            let buttons = try #require(canvas.accessibilityChildren() as? [NSAccessibilityElement])
            let selected = try #require(buttons.first)
            try #require(selected.accessibilityPerformPress())
            _ = try await control("Connections", in: identifier)
            _ = try await control("End", in: identifier)
            try await Task.sleep(for: .milliseconds(250))
            try await run(.pan, canvas: canvas, window: window, scope: initial.scope)
            try await run(.zoom, canvas: canvas, window: window, scope: initial.scope)
            canvas.requestMeasuredCamera(GraphCamera())
            try await waitUntil { canvas.viewport?.camera == GraphCamera() }
            try await idle(canvas)

            let committed = try await brush(
                canvas, in: window, identifier: identifier, library: library, arm: "web")
            try await idle(committed)

            // The Strata commit is its own arm: it moves rows and redraws each cap.
            settings.layout = .strata
            let shorter = try await mounted(window) { (1...Self.strataLimit).contains($0.nodes) }
            let scope = try #require(shorter.firstMeasurement?.scope)
            try await waitUntil(timeout: .seconds(300)) {
                GraphSectionModel.measuredStrataRows(store: store, scope: scope, checkpoint: true) != nil
            }
            let last = try await brush(shorter, in: window, identifier: identifier, library: library, arm: "strata")
            try await idle(last)
        }

        /// Moves the range's end back one day with the real time strip: preview, then one commit.
        private func brush(
            _ canvas: GraphCanvasView, in window: NSWindow, identifier: String, library: LibraryWindowModel,
            arm: String
        ) async throws -> GraphCanvasView {
            let range = try #require(library.state.lens.range)
            let before = try #require(canvas.viewport?.measurement)
            let end = try await control("End", in: identifier)
            let previewStart = CACurrentMediaTime()
            try #require(AXUIElementPerformAction(end, kAXDecrementAction as CFString) == .success)
            try await waitUntil { canvas.viewport?.measurement?.preview == true }
            let preview = try #require(canvas.viewport?.measurement)
            try #require(preview.preview && preview.scope == before.scope && preview.labels == 0)
            try #require(preview.edges > 0 && preview.edges <= before.edges && library.state.lens.range == range)
            let apply = try await control("Apply", in: identifier)
            let commitStart = CACurrentMediaTime()
            try #require(AXUIElementPerformAction(apply, kAXPressAction as CFString) == .success)
            let committed = try await mounted(window) { $0.scope != before.scope }
            let settled = try #require(committed.viewport?.measurement)
            try #require(
                library.state.lens.range
                    == DateInterval(start: range.start, end: range.end.addingTimeInterval(-86_400)))
            try #require(!settled.preview && settled.labels > 0)
            // Web draws every matching edge, so the masked preview and the committed frame must agree.
            if arm == "web" { try #require(preview.edges < before.edges && settled.edges == preview.edges) }
            print(
                "graph-window brush=\(arm) previewEdges=\(preview.edges) filterMS=\(preview.filterMS) "
                    + "previewMS=\((preview.presented - previewStart) * 1_000) commitMS=\((settled.presented - commitStart) * 1_000)"
            )
            return committed
        }

        // Two passes ensure even forward links resolve to retained notes. The hash covers the
        // logical corpus, excluding the store's random encryption, journal and version IDs.
        fileprivate nonisolated static func seed(_ store: LocalStore, start: Date) async throws -> String {
            try await store.withWrite { db in
                var hasher = SHA256()
                let adapter = NoteIndexAdapter()
                func name(_ i: Int) -> String { "Entry \(i)" }
                func id(_ i: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", i) }
                let created = StoreTime.string(from: start)
                for i in 0..<20_000 {
                    try Task.checkCancellation()
                    _ = try ChangeJournal.createNote(db, title: name(i), body: "", createdAt: created, noteID: id(i))
                }
                for i in 0..<20_000 {
                    try Task.checkCancellation()
                    let offsets = i.isMultiple(of: 2) ? [1, 97, 991] : [1, 97]
                    let body = offsets.map { "[[\(name((i + $0) % 20_000))]]" }.joined(separator: " ")
                    let date = start.addingTimeInterval(Double(i % 180) * 86_400 + 43_200)
                    let stamp = StoreTime.string(from: date)
                    hasher.update(data: Data("\(id(i)) \(name(i)) \(stamp) \(body)\n".utf8))
                    _ = try ChangeJournal.commit(
                        db, noteID: id(i), title: name(i), body: body, author: .owner,
                        turnID: nil, runs: nil, createdAt: stamp, indexedAt: stamp)
                    try NoteGraph.write(
                        db, noteID: id(i), input: adapter.index(title: name(i), body: body), author: "owner")
                }
                return hasher.finalize().map { String(format: "%02x", $0) }.joined()
            }
        }

        private func control(_ label: String, in identifier: String) async throws -> AXUIElement {
            var result: AXUIElement?
            try await waitUntil {
                result =
                    AXFrames.read(windowIdentifier: identifier).first { $0.label == label && !$0.frame.isEmpty }?
                    .element
                return result != nil
            }
            return try #require(result)
        }

        private func mounted(
            _ window: NSWindow, where matches: @escaping (Sample) -> Bool
        ) async throws -> GraphCanvasView {
            func find(_ view: NSView) -> GraphCanvasView? {
                if let canvas = view as? GraphCanvasView, let sample = canvas.viewport?.measurement,
                    matches(sample), canvas.surface != nil, !canvas.isHiddenOrHasHiddenAncestor
                {
                    return canvas
                }
                for child in view.subviews {
                    if let match = find(child) { return match }
                }
                return nil
            }
            var canvas: GraphCanvasView?
            try await waitUntil(timeout: .seconds(300)) {
                canvas = window.contentView.flatMap { find($0) }
                return canvas != nil && window.isKeyWindow
            }
            return try #require(canvas, "No production Metal presentation, List fallback cannot qualify")
        }

        private func idle(_ canvas: GraphCanvasView) async throws {
            try await Task.sleep(for: .milliseconds(250))
            let submitted = canvas.submittedFrames
            let presented = canvas.presentedFrames
            try await Task.sleep(for: .milliseconds(500))
            try #require(canvas.window?.isKeyWindow == true && canvas.surface != nil)
            try #require(canvas.submittedFrames == submitted && canvas.presentedFrames == presented)
            print("graph-window idleMS=500 submissions=0 presentations=0")
        }

        private enum Arm { case pan, zoom }

        @MainActor private final class Driver: NSObject {
            let canvas: GraphCanvasView
            let arm: Arm
            var ticks = 0
            init(_ canvas: GraphCanvasView, arm: Arm) {
                self.canvas = canvas
                self.arm = arm
            }
            @objc func step(_ link: CADisplayLink) {
                ticks += 1
                let phase = sin(Double(ticks) * 0.037)
                let size = canvas.bounds.size
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                // Keep every endpoint on screen throughout both arms.
                let zoom = arm == .pan ? 0.8 : 0.85 + 0.10 * phase
                let x = arm == .pan ? size.width * phase * 0.07 : 0
                let camera = GraphCamera().scaled(by: zoom, at: center, in: size).moved(
                    by: CGPoint(x: x, y: 0), in: size)
                canvas.requestMeasuredCamera(camera)
            }
        }

        private func run(_ arm: Arm, canvas: GraphCanvasView, window: NSWindow, scope: UUID) async throws {
            // Exclude the change from fit or the previous arm from this arm's timing.
            let center = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
            let baseline = GraphCamera().scaled(by: arm == .pan ? 0.8 : 0.85, at: center, in: canvas.bounds.size)
            canvas.requestMeasuredCamera(baseline)
            try await waitUntil { canvas.viewport?.camera == baseline }
            try #require(canvas.viewport?.camera == baseline)
            var frames: [Sample] = []
            let driver = Driver(canvas, arm: arm)
            let link = canvas.displayLink(target: driver, selector: #selector(Driver.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            canvas.onMeasuredPresentation = { sample in
                if sample.camera != frames.last?.camera { frames.append(sample) }
            }
            defer {
                link.invalidate()
                canvas.onMeasuredPresentation = nil
            }
            link.add(to: .main, forMode: .common)
            try await waitUntil(timeout: .seconds(60)) { frames.count >= 301 || !window.isKeyWindow }
            link.invalidate()
            canvas.onMeasuredPresentation = nil
            try #require(window.isKeyWindow && frames.count >= 301)
            let labeled = frames.allSatisfy {
                $0.scope == scope && !$0.preview && $0.labels > 0 && $0.nodes == 20_000 && $0.edges == 50_000
            }
            try #require(labeled, "A presented frame lost labels, scope or visible geometry")
            let intervals = zip(frames, frames.dropFirst()).map { ($1.presented - $0.presented) * 1_000 }.sorted()
            let minimum = try #require(intervals.first)
            try #require(minimum > 0)
            let maxMS = try #require(intervals.last)
            let p95 = intervals[Int(ceil(Double(intervals.count) * 0.95)) - 1]
            print(
                "graph-window arm=\(arm) nodes=20000 edges=50000 minLabels=\(frames.map(\.labels).min() ?? 0) "
                    + "presents=\(frames.count) ticks=\(driver.ticks) intervals=\(intervals.count) p50MS=\(intervals[intervals.count / 2]) "
                    + "p95MS=\(p95) maxMS=\(maxMS) over8.3MS=\(intervals.filter { $0 > 8.3 }.count)")
            print("graph-window arm=\(arm) presentedSeconds=\(frames.map(\.presented))")
            try await Task.sleep(for: .milliseconds(250))
        }

        fileprivate final class Resources: LanguageModelInstalls {
            var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
            var isGuardHeld: Bool { false }
            func register(_ specs: [ModelSpec]) {}
            func guardChanges() -> AsyncStream<Bool> { AsyncStream { _ in } }
        }
    }

    /// Opt in with TEST_RUNNER_HALO_GRAPH_LOAD_PERF=1 and an optimized test host. It needs no window and no GPU.
    @MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_GRAPH_LOAD_PERF"] == "1"))
    struct GraphLoadPerformanceTests {
        /// Loading and layout without a window, so each part has its own time.
        @Test(.timeLimit(.minutes(10)))
        func loadAndLayout() async throws {
            let fixture = try await LibraryTestStore()
            defer { fixture.remove() }
            let start = Date(timeIntervalSince1970: 1_767_225_600)
            _ = try await GraphWindowPerformanceTests.seed(fixture.store, start: start)
            print("graph-window seeded")
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let range = DateInterval(start: start, duration: 180 * 86_400)
            let gate = GraphCanvasAdmission(gate: NotesWorkGate(), resources: GraphWindowPerformanceTests.Resources())
            let reader = GraphStore(store: fixture.store)
            let scope = GraphEvidenceScope(
                notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
            var began = CACurrentMediaTime()
            let snapshot = try await reader.load(scope: scope, time: .during(range))
            print("graph-window loadMS=\((CACurrentMediaTime() - began) * 1_000) edges=\(snapshot.edges.count)")
            try #require(snapshot.nodes.count == 20_000 && snapshot.edges.count == 50_000)
            for layout in [GraphCanvasScene.Layout.strata, .web] {
                began = CACurrentMediaTime()
                let scene = try await GraphCanvasScene.build(
                    snapshot: snapshot, calendar: calendar, presentationID: UUID(), layout: layout,
                    wait: gate.layoutWait)
                print("graph-window layout=\(layout) layoutMS=\((CACurrentMediaTime() - began) * 1_000)")
                #expect(scene.positions.count == 20_000)
            }
        }
    }
#endif
