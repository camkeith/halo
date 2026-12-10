#if DEBUG
    import AppKit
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
            }
        }
    }
#endif
