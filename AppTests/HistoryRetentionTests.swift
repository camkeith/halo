import AppKit
import HaloPlatform
import Testing

@testable import Halo

/// The retention scheduler (add-dictation-history D5) with a test clock and a private notification center: no wall
/// clock, no real wake and no store.
@MainActor @Suite struct HistoryRetentionTests {
    @MainActor final class Applied {
        /// Each sweep's recomputed windows; nil for a sweep alone.
        var windows: [HistoryRetention.Windows?] = []
    }

    let clock = TestClock()
    let center = NotificationCenter()
    let settings = temporaryHistorySettings()
    let applied = Applied()

    func makeRetention() -> HistoryRetention {
        let applied = applied
        return HistoryRetention(settings: settings, clock: clock, center: center) { applied.windows.append($0) }
    }

    /// Lets queued main-actor work run without moving the test clock.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test func startAppliesTheCurrentWindows() async {
        settings.keep = .sevenDays
        settings.audio = .oneDay
        let retention = makeRetention()
        retention.start()
        #expect(await eventually { applied.windows.count == 1 })
        #expect(
            applied.windows == [
                HistoryRetention.Windows(keepSeconds: 7 * 86_400, audioSeconds: 86_400, untilTranscribed: false)
            ])
        retention.stop()
    }

    @Test func aChangeAppliesOnceAfterTheDebounce() async {
        let retention = makeRetention()
        retention.start()
        #expect(await eventually { applied.windows.count == 1 && clock.sleepers == 1 })
        settings.keep = .forever
        settings.audio = .untilTranscribed
        #expect(await eventually { clock.sleepers == 2 })
        clock.advance(by: .milliseconds(499))
        await settle()
        #expect(applied.windows.count == 1)
        clock.advance(by: .milliseconds(1))
        #expect(await eventually { applied.windows.count == 2 })
        let expected = HistoryRetention.Windows(keepSeconds: nil, audioSeconds: 0, untilTranscribed: true)
        #expect(applied.windows.last == expected)
        await settle()
        #expect(applied.windows.count == 2)
        retention.stop()
    }

    @Test func anHourSweepsOnce() async {
        let retention = makeRetention()
        retention.start()
        #expect(await eventually { applied.windows.count == 1 && clock.sleepers == 1 })
        clock.advance(by: HistoryRetention.interval)
        #expect(await eventually { applied.windows.count == 2 })
        // The hour only sweeps: the windows did not change, so no row is rewritten.
        #expect(applied.windows.last == .some(nil))
        #expect(await eventually { clock.sleepers == 1 })
        await settle()
        #expect(applied.windows.count == 2)
        retention.stop()
    }

    @Test func aWakeSweepsOnce() async {
        let retention = makeRetention()
        retention.start()
        #expect(await eventually { applied.windows.count == 1 })
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await eventually { applied.windows.count == 2 })
        #expect(applied.windows.last == .some(nil))
        await settle()
        #expect(applied.windows.count == 2)
        retention.stop()
    }

    @Test func nothingRunsAfterStop() async {
        let retention = makeRetention()
        retention.start()
        #expect(await eventually { applied.windows.count == 1 && clock.sleepers == 1 })
        retention.stop()
        #expect(await eventually { clock.sleepers == 0 })
        settings.keep = .oneDay
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        clock.advance(by: HistoryRetention.interval * 2)
        await settle()
        #expect(applied.windows.count == 1)
    }
}
