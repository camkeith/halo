import AppKit
import ApplicationServices
import CoreGraphics
import HaloPlatform
import HaloUI
import QuartzCore
import Synchronization
import Testing

/// Hosted AX reader (add-notch-island task 5.2). A blocking read must not stall the hotkey frame,
/// the hover gate, or the main actor.
@Suite @MainActor struct AXReaderTests {
    @Test func readRunsOnTheDedicatedThread() async {
        let reader = AXReader()
        let result = await reader.read(pid: 3) { () -> String? in
            Thread.current.name
        }
        #expect(result == .value(AXReader.threadName))
    }

    @Test func readsShareOneSerialThread() async {
        let reader = AXReader()
        let depth = Mutex(0)
        let peak = Mutex(0)
        let work: @Sendable () -> Int? = {
            let now = depth.withLock { value -> Int in
                value += 1
                return value
            }
            peak.withLock { $0 = max($0, now) }
            Thread.sleep(forTimeInterval: 0.05)
            depth.withLock { $0 -= 1 }
            return 1
        }
        async let first = reader.read(pid: 1, perform: work)
        async let second = reader.read(pid: 2, perform: work)
        _ = await first
        _ = await second
        #expect(peak.withLock { $0 } == 1)
    }

    @Test func blockingReadLeavesTheHotkeyFramePeekAndMainActorAlone() async {
        let reader = AXReader()
        let heartbeat = MainHeartbeat()
        heartbeat.start()
        try? await Task.sleep(for: .milliseconds(20))
        heartbeat.reset()

        let seen = Mutex<String?>(nil)
        let started = ContinuousClock.now
        async let result = reader.read(pid: 99) { () -> Int? in
            seen.withLock { $0 = Thread.current.name }
            Thread.sleep(forTimeInterval: 2)
            return 7
        }

        let hotkey = ContinuousClock.now
        var framed = ContinuousClock.now
        IslandMachine.commitHotkey(flush: { framed = .now }, capture: {})
        let hz = Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        let frame = Duration.milliseconds(Int((1_000.0 / hz).rounded(.up)))
        #expect(hotkey.duration(to: framed) < timingBudget(frame))

        let origin = ContinuousClock.now
        var gate = HoverGate()
        var peeked: Duration?
        while origin.duration(to: .now) < .milliseconds(140) {
            let elapsed = origin.duration(to: .now)
            let seconds = Self.seconds(elapsed)
            let phase = gate.handle(
                HoverGate.Sample(
                    time: seconds, location: CGPoint(x: 80, y: 8), insideSensor: true, insideKeepZone: true))
            if phase == .peek || phase == .open {
                peeked = elapsed
                break
            }
            // Yield so the heartbeat can run. A blocked main actor shows up as a gap over 16 ms.
            try? await Task.sleep(for: .milliseconds(4))
        }
        let peekLimit = Duration.milliseconds(Int(HaloTokens.Island.gatePeekContinuousMs) + 16)
        #expect(peeked != nil)
        #expect((peeked ?? .seconds(9)) < timingBudget(peekLimit))

        let value = await result
        let elapsed = started.duration(to: .now)
        #expect(value == .unknown)
        #expect(elapsed < timingBudget(.milliseconds(120)))
        #expect(seen.withLock { $0 } == AXReader.threadName)
        #expect(heartbeat.stop() < timingBudget(.milliseconds(16)))
    }

    @Test func secondCallWhileTheFirstIsPastItsDeadlineIsUnknownAtOnce() async {
        let reader = AXReader()
        async let first = reader.read(pid: 11) { () -> Int? in
            Thread.sleep(forTimeInterval: 2)
            return 1
        }
        try? await Task.sleep(for: .milliseconds(150))
        let start = ContinuousClock.now
        let second = await reader.read(pid: 11) { 2 as Int? }
        #expect(second == .unknown)
        #expect(start.duration(to: .now) < timingBudget(.milliseconds(30)))
        #expect(await first == .unknown)
    }

    @Test func everyReturnedElementIsPreparedBeforeItIsRead() {
        struct Element: Equatable, Sendable {
            var id: String
        }
        let system = Element(id: "system")
        let app = Element(id: "app")
        let window = Element(id: "window")
        let child = Element(id: "child")
        let log = Mutex<[String]>([])
        let value = AXPreparedChain.read(
            root: app,
            isSystemWide: { $0 == system },
            steps: ["AXFocusedWindow", "AXChildren", "AXTitle"],
            prepare: { element in log.withLock { $0.append("prepare \(element.id)") } },
            copy: { element, name in
                log.withLock { $0.append("read \(element.id) \(name)") }
                if element.id == "app" { return window }
                if element.id == "window" { return child }
                return nil
            },
            value: { element, name in
                log.withLock { $0.append("read \(element.id) \(name)") }
                return element.id == "child" && name == "AXTitle"
            })
        #expect(value == true)
        #expect(
            log.withLock { $0 } == [
                "prepare app", "read app AXFocusedWindow", "prepare window", "read window AXChildren",
                "prepare child", "read child AXTitle",
            ])
    }

    @Test func systemWideElementIsNeverPrepared() {
        struct Element: Equatable {
            var id: String
        }
        let system = Element(id: "system")
        var prepared: [String] = []
        let value = AXPreparedChain.read(
            root: Element(id: "app"),
            isSystemWide: { $0 == system },
            steps: ["AXFocusedWindow", "AXFullScreen"],
            prepare: { prepared.append($0.id) },
            copy: { _, _ in system },
            value: { _, _ in "no" })
        #expect(value == nil)
        #expect(prepared == ["app"])

        var calls = 0
        AXMessaging.prepare(AXUIElementCreateSystemWide()) { _, _ in calls += 1 }
        #expect(calls == 0)
        AXMessaging.prepare(AXUIElementCreateApplication(1)) { _, seconds in
            calls += 1
            #expect(seconds == AXMessaging.timeout)
        }
        #expect(calls == 1)
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

private final class MainHeartbeat: Sendable {
    private struct Sample: Sendable {
        var last = ContinuousClock.now
        var max: Duration = .zero
        var running = false
    }

    private let state = Mutex(Sample())

    func start() {
        state.withLock { sample in
            sample = Sample(last: .now, max: .zero, running: true)
        }
        schedule()
    }

    func reset() {
        state.withLock { sample in
            sample.last = .now
            sample.max = .zero
        }
    }

    func stop() -> Duration {
        state.withLock { sample in
            sample.running = false
            return sample.max
        }
    }

    private func schedule() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(4)) { [self] in
            let keepGoing = self.state.withLock { sample -> Bool in
                guard sample.running else { return false }
                let now = ContinuousClock.now
                let gap = sample.last.duration(to: now)
                if gap > sample.max { sample.max = gap }
                sample.last = now
                return true
            }
            if keepGoing { self.schedule() }
        }
    }
}
