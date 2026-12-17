#if DEBUG
    import AppKit
    import HaloUI
    import Testing

    @testable import Halo

    @Suite @MainActor struct GraphRendererSpikeTests {
        @Test func denseFixtureHasStablePointSpaceHits() throws {
            let scene = GraphRendererSpikeScene(count: 20_000)
            let size = CGSize(width: 900, height: 600)
            #expect(scene.count == 20_000)
            for id in [0, 1, 2, 9_999, 19_999] {
                let center = try #require(scene.center(of: id, in: size))
                #expect(scene.hit(at: center, in: size) == id)
                let resized = CGSize(width: size.width * 2, height: size.height * 2)
                #expect(scene.hit(at: CGPoint(x: center.x * 2, y: center.y * 2), in: resized) == id)
            }
            #expect(scene.hit(at: .zero, in: size) == nil)
            #expect(scene.hit(at: CGPoint(x: -1, y: 10), in: size) == nil)
            #expect(scene.center(of: 20_000, in: size) == nil)
        }

        @Test func hitUsesTheDrawnShapeAndNotTheWholeCell() throws {
            let scene = GraphRendererSpikeScene(count: 3)
            let size = CGSize(width: 300, height: 200)
            for id in 0..<3 {
                let center = try #require(scene.center(of: id, in: size))
                let radius = scene.radius(in: size)
                let corner = CGPoint(x: center.x + radius * 0.9, y: center.y + radius * 0.9)
                #expect(scene.hit(at: corner, in: size) == (id == 1 ? id : nil))
            }
        }

        @Test func frameLoopRunsOnlyWhileActiveAndDrawable() {
            #expect(GraphRendererSpikeActivity(visible: true, active: true, dirty: false).wantsLink)
            #expect(!GraphRendererSpikeActivity(visible: true, active: false, dirty: true).wantsLink)
            #expect(!GraphRendererSpikeActivity(visible: false, active: true, dirty: true).wantsLink)
            #expect(GraphRendererSpikeActivity(visible: true, active: false, dirty: true).wantsFrame)
            #expect(!GraphRendererSpikeActivity(visible: true, active: false, dirty: false).wantsFrame)
            #expect(!GraphRendererSpikeActivity(visible: false, active: true, dirty: true).wantsFrame)
        }

        @Test func debugFixtureDoesNotEnableTheShippingRoute() {
            #expect(!LibrarySectionRegistry.shipping.visibleSections.contains(.graph))
            #expect(GraphRendererSpikeFixture.state.destination == .section(.graph))
            #expect(GraphRendererSpikeFixture.state.registry.visibleSections == [.graph])
            #expect(GraphRendererSpikeFixture.requestedCount(["Halo", "-HaloGraphRendererSpike", "20000"]) == 20_000)
            #expect(GraphRendererSpikeFixture.requestedCount(["Halo", "-HaloGraphRendererSpike", "20001"]) == nil)
            #expect(GraphRendererSpikeFixture.requestedCount(["Halo"]) == nil)
        }

        @Test(
            .enabled(if: ProcessInfo.processInfo.environment["HALO_GRAPH_GPU_TESTS"] == "1"),
            .timeLimit(.minutes(1))
        )
        func presentsDenseFixtureInKey120HzLibraryWindowThenStops() async throws {
            let canvas = try GraphRendererSpikeView(scene: GraphRendererSpikeScene(count: 20_000))
            let window = GraphRendererSpikeFixture.makeWindow(canvas: canvas)
            defer {
                canvas.setActive(false)
                window.close()
            }
            var presents: [(request: TimeInterval, time: TimeInterval)] = []
            canvas.onPresented = { request, time in
                if time > 0 { presents.append((request, time)) }
            }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try await wait { window.isKeyWindow && !presents.isEmpty }
            #expect(canvas.window === window)
            let screen = try #require(window.screen)
            #expect(screen.maximumFramesPerSecond >= 120)
            #expect(!canvas.isLinkRunning)
            let first = try #require(presents.first)
            try #require(first.time >= first.request)

            let firstActive = presents.count
            canvas.setActive(true)
            try await wait { presents.count >= firstActive + 301 }
            #expect(window.isKeyWindow)
            let times = presents.dropFirst(firstActive).map(\.time).sorted()
            let intervals = zip(times, times.dropFirst()).map { ($1 - $0) * 1_000 }.sorted()
            let p95 = intervals[Int((Double(intervals.count) * 0.95).rounded(.up)) - 1]
            canvas.setActive(false)
            // Let the last submitted frame present before taking the idle baseline.
            try await Task.sleep(for: .milliseconds(250))
            let idleSubmissions = canvas.submittedFrames
            let idlePresents = presents.count
            try await Task.sleep(for: .milliseconds(500))
            #expect(!canvas.isLinkRunning)
            #expect(canvas.submittedFrames == idleSubmissions)
            #expect(presents.count == idlePresents)
            print(
                "graph renderer spike nodes=20000 scale=\(window.backingScaleFactor) "
                    + "displayHz=\(screen.maximumFramesPerSecond) firstRequestToPresentMs=\((first.time - first.request) * 1_000) "
                    + "activeIntervals=\(intervals.count) activeP95Ms=\(p95) activeMaxMs=\(intervals.last ?? 0) "
                    + "idleSubmissions=\(canvas.submittedFrames - idleSubmissions) idlePresents=\(presents.count - idlePresents)"
            )

            // Updating the key window's size and appearance must present while the link stays off.
            var afterInvalidation = presents.count
            window.setContentSize(CGSize(width: 1_020, height: 700))
            try await wait { presents.count > afterInvalidation }
            #expect(!canvas.isLinkRunning)
            afterInvalidation = presents.count
            let isDark = canvas.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            window.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
            try await wait { presents.count > afterInvalidation }
            #expect(!canvas.isLinkRunning)
        }

        private func wait(until predicate: () -> Bool) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(10)
            while !predicate(), clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(predicate(), "Timed out waiting for the key library window or actual drawable presents")
        }

        @Test func frameInputsTrackBackingPixelsAndAppearanceWithoutChangingHits() throws {
            let scene = GraphRendererSpikeScene(count: 1)
            let size = CGSize(width: 301, height: 201)
            let light = GraphRendererSpikeFrame(size: size, scale: 1, appearance: .aqua)
            let dark = GraphRendererSpikeFrame(size: size, scale: 2, appearance: .darkAqua)
            #expect(light.drawableSize == size)
            #expect(dark.drawableSize == CGSize(width: 602, height: 402))
            #expect(light.ground != dark.ground)
            #expect(light.ink != dark.ink)
            let center = try #require(scene.center(of: 0, in: light.size))
            #expect(scene.hit(at: center, in: dark.size) == 0)
        }
    }
#endif
