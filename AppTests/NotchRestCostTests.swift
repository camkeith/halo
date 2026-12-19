#if DEBUG
    import AppKit
    import HaloPlatform
    import HaloUI
    import Synchronization
    import Testing

    @testable import Halo

    @MainActor @Suite struct NotchRestCostTests {
        @Test func closingTheDialReturnsToSensorOnlyRest() async throws {
            let fixture = Fixture()
            defer { fixture.stop() }
            try await fixture.waitForRest()
            fixture.expectRest()

            fixture.host.showControls()
            try #require(fixture.canvas.isShown)
            #expect(fixture.host.restCost.eventMonitors == 2)
            #expect(fixture.host.restCost.scheduledTimers > 0)
            #expect(!fixture.canvas.sensorActive)

            fixture.host.dialKey(.close)
            // Only the retract animation should still have a deadline.
            #expect(fixture.host.restCost.scheduledTimers == 1)
            try await fixture.waitForRest()
            fixture.expectRest()
        }

        /// add-notch-membrane M14: at rest with the membrane gate open, one more click-through window with one
        /// tracking area, and still no monitor, display link, timer or menu observer.
        @Test func restWithTheMembraneGateOpenAddsOnlyTheApproachWindow() async throws {
            let fixture = Fixture(reduceMotion: false)
            defer { fixture.stop() }
            try await fixture.waitForRest()
            fixture.expectRest()
            #expect(fixture.host.membraneGateOpen)
            #expect(fixture.canvas.approachActive)
            #expect(fixture.canvas.approachWindow.ignoresMouseEvents)
            #expect(fixture.canvas.approachWindow.approach.trackingAreas.count == 1)
            #expect(!fixture.host.membraneCost.observer)
            #expect(!fixture.host.membraneCost.readInFlight)

            // A pointer moving far below the band reaches nothing (a tracking area sees only its own rect).
            fixture.host.membraneSample(NotchPointer(location: CGPoint(x: 860, y: 400), buttons: 0))
            fixture.expectRest()
            #expect(!fixture.host.membraneCost.observer)
            #expect(!fixture.host.membraneCost.readInFlight)

            // With On click the gate closes and the approach window leaves.
            var snapshot = fixture.host.snapshot
            snapshot.settings.openOnClick = true
            fixture.host.update(snapshot)
            #expect(!fixture.canvas.approachActive)
            fixture.expectRest()
        }

        /// Both areas exist before the pointer arrives: macOS 27.3 defers `updateTrackingAreas()` until then.
        @Test func pointerViewsHaveTheirTrackingAreaFromTheStart() {
            #expect(NotchSensorView().trackingAreas.count == 1)
            #expect(NotchApproachView().trackingAreas.count == 1)
        }

        @Test func animatedDialCountsTheHullLinkUntilItReturnsToRest() async throws {
            let fixture = Fixture(reduceMotion: false)
            defer { fixture.stop() }
            try await fixture.waitForRest()
            fixture.expectRest()

            let hull = fixture.canvas.panel.content.hull
            fixture.host.showControls()
            try #require(hull.hull.animation(forKey: "path") != nil)
            #expect(fixture.host.restCost.displayLinkRunning, "the opening hull has a live display link")
            try await waitUntil(timeout: timingBudget(.seconds(2))) {
                hull.hull.animation(forKey: "path") == nil
            }

            fixture.host.dialKey(.close)
            let rest = NotchLayout.target(.rest, metrics: .thisMac)
            try await waitUntil(timeout: timingBudget(.seconds(2))) { hull.target == rest }
            try #require(hull.hull.animation(forKey: "path") != nil)
            #expect(fixture.host.restCost.displayLinkRunning, "the retracting hull has a live display link")
            try await fixture.waitForRest()
            fixture.expectRest()
        }

        @Test func readyWingsFadeBeforeTheLandingHullClipsTheLatencyReading() async throws {
            let fixture = Fixture(reduceMotion: false)
            defer { fixture.stop() }
            try await fixture.waitForRest()
            let host = fixture.host
            host.lastLatency = 0.38
            host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
            var snapshot = host.snapshot
            snapshot.settings.showLatency = true
            snapshot.state = .listening(.pushToTalk, sessionID: UUID())
            host.update(snapshot)
            snapshot.state = .inserted(.verified, appName: "Notes")
            host.update(snapshot)

            let panel = fixture.canvas.panel.content
            try #require(host.capture == .ready)
            try #require(fixture.canvas.isShown)
            let rest = NotchLayout.target(.rest, metrics: .thisMac)
            try await waitUntil(timeout: timingBudget(.seconds(2))) { panel.hull.target == rest }

            let layer = try #require(panel.host.layer)
            let fade = try #require(layer.animation(forKey: "readyLanding") as? CAKeyframeAnimation)
            let path = try #require(panel.hull.hull.animation(forKey: "path") as? CAKeyframeAnimation)
            let opacities = try #require(fade.values as? [Double])
            let paths = try #require(path.values as? [CGPath])
            #expect(fade.keyTimes == path.keyTimes)
            #expect(fade.duration == path.duration)
            #expect(opacities.first == 1)
            #expect(opacities.contains { $0 > 0 && $0 < 1 })
            #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $0 >= $1 })
            let firstTransparent = try #require(opacities.firstIndex(of: 0))
            try #require(paths.indices.contains(firstTransparent))
            let rightWall = paths[firstTransparent].boundingBox.maxX - rest.e - panel.bounds.midX
            // The design's 37.4 pt latency figure starts 6 pt beyond the housing.
            let readingRight = NotchMetrics.thisMac.n / 2 + 6 + 37.4
            #expect(rightWall >= readingRight, "the whole reading should still fit when it finishes fading")

            host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
            #expect(layer.animation(forKey: "readyLanding") == nil)
            #expect(layer.opacity == 1, "the next dictation cannot inherit the outgoing fade")
        }

        @Test func gapTimerRunsForACompactWingAndStopsAtRest() async throws {
            let fixture = Fixture()
            defer { fixture.stop() }
            try await fixture.waitForRest()
            fixture.expectRest()

            let notice = NoticeCatalog.h2()
            fixture.host.post(notice)
            try #require(fixture.host.committed == .compactNotice(hovered: false))
            try await waitUntil(timeout: timingBudget(.seconds(2))) {
                !fixture.gapSleeps.durations.isEmpty
            }
            #expect(fixture.gapSleeps.durations == [.seconds(5)])
            #expect(fixture.gaps.hasPeriodicTimer)

            fixture.notices.resolve(key: notice.key)
            try await fixture.waitForRest()
            fixture.expectRest()
        }

        private final class GapSleeps: Sendable {
            private let recorded = Mutex<[Duration]>([])

            var durations: [Duration] { recorded.withLock { $0 } }

            func sleep(for duration: Duration) async {
                recorded.withLock { $0.append(duration) }
                try? await Task.sleep(for: duration)
            }
        }

        @MainActor private final class Fixture {
            let canvas: LiveNotchCanvas
            let gaps: MenuBarGaps
            let gapSleeps = GapSleeps()
            let pointer = NotchTestPointer()
            let notices: NoticeCenter
            let host: IslandHost

            init(reduceMotion: Bool = true) {
                gaps = MenuBarGaps(reader: { [] }, sleep: gapSleeps.sleep(for:))
                let metrics = NotchMetrics.thisMac
                canvas = LiveNotchCanvas(
                    metrics: metrics, level: { -12 }, actions: NotchContentActions(), sensor: { _ in })
                var noticeDeps = NoticeCenter.Dependencies()
                noticeDeps.defaults = NotchRig.scratchDefaults()
                noticeDeps.announce = { _ in }
                noticeDeps.idleSeconds = { 0 }
                notices = NoticeCenter(noticeDeps)
                var deps = IslandHost.Dependencies(makeCanvas: { [canvas] _, _ in canvas }, notices: notices)
                deps.pointer = pointer.provider
                deps.monitors = pointer.monitors
                deps.popUpMenuOnScreen = { false }
                deps.gapsPeriodic = { [gaps] in gaps.setPeriodic($0) }
                deps.download = { NotchDownload(figure: .download(modelName: "Fixture model", percent: 25)) }
                host = IslandHost(deps)
                var snapshot = IslandHost.Snapshot()
                snapshot.surface = .island
                snapshot.metrics = metrics
                snapshot.reduceMotion = reduceMotion
                host.update(snapshot)
            }

            func waitForRest() async throws {
                try await waitUntil(timeout: timingBudget(.seconds(2))) {
                    !self.canvas.isShown && self.canvas.sensorActive
                        && self.canvas.sensorWindow.sensor.trackingAreas.count == 1
                }
            }

            func expectRest(sourceLocation: SourceLocation = #_sourceLocation) {
                let cost = host.restCost
                #expect(cost.eventMonitors == 0, sourceLocation: sourceLocation)
                #expect(!cost.displayLinkRunning, sourceLocation: sourceLocation)
                #expect(cost.scheduledTimers == 0, sourceLocation: sourceLocation)
                #expect(!gaps.hasPeriodicTimer, sourceLocation: sourceLocation)
                #expect(!canvas.isShown, sourceLocation: sourceLocation)
                #expect(canvas.sensorActive, sourceLocation: sourceLocation)
                #expect(canvas.sensorWindow.sensor.trackingAreas.count == 1, sourceLocation: sourceLocation)
            }

            func stop() {
                gaps.setPeriodic(false)
                canvas.orderOut()
                canvas.sensorActive = false
                canvas.approachActive = false
            }
        }
    }
#endif
