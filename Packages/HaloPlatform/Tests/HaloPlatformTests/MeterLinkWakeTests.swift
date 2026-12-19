import Foundation
import HaloPlatform
import Testing

@Suite struct MeterLinkWakeTests {
    @Test func waiterLetsItsOwnerDeinitializeDuringWake() throws {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var wake: MeterLinkWake? = MeterLinkWake()
        let observed = { [weak wake] in wake }
        wake?.start {
            started.signal()
            resume.wait()
        }
        defer {
            observed()?.stop()
            resume.signal()
        }
        wake?.signal()
        try #require(started.wait(timeout: .now() + waitLimit(.seconds(2)) / .seconds(1)) == .success)

        wake = nil
        #expect(observed() == nil)
    }

    @Test func signalDeliversWakeWithinSixteenMilliseconds() async {
        let wake = MeterLinkWake()
        let box = WakeBox()
        wake.start {
            box.mark()
        }
        // Let the waiter attach.
        try? await Task.sleep(nanoseconds: 20_000_000)
        let t0 = ContinuousClock.now
        wake.signal()
        let deadline = t0 + waitLimit(.seconds(1))
        while ContinuousClock.now < deadline {
            if box.fired { break }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        wake.stop()
        #expect(box.fired)
        let elapsed = t0.duration(to: ContinuousClock.now)
        #expect(elapsed < timingBudget(.milliseconds(16)))
    }
}

private final class WakeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _fired = false
    var fired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _fired
    }
    func mark() {
        lock.lock()
        _fired = true
        lock.unlock()
    }
}
