import Foundation
import HaloPlatform
import Testing

@Suite struct MeterLinkWakeTests {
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
        for _ in 0..<40 {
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
