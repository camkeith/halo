import AppKit
import HaloPlatform
import HaloUI
import QuartzCore
import Testing

@testable import Halo

/// Hosted silence pause (add-notch-island task 4.3). Synthetic levels drive a real display link.
/// The sink receiver is created in a nonisolated function and wakes the link on the gate-open edge.
@Suite @MainActor struct SilencePauseLinkTests {
    @Test func pausesAfterSilenceAndWakesOnTheGateEdge() async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless], backing: .buffered,
            defer: false)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        window.contentView = view
        let ticks = LinkTicks()
        let meter = IslandMeterLink()
        meter.attach(to: view, target: ticks, selector: #selector(LinkTicks.tick(_:)))
        let receiver = makeSink(wake: meter.wake)
        meter.connect(receiver)
        meter.startWaiter()
        try? await Task.sleep(for: .milliseconds(50))
        meter.unpause()
        #expect(!meter.isPaused)

        let closed = CaptureMeterReading(
            lowDBFS: -100, highDBFS: -100, gateOpened: false, gateOpen: false, digitalSilence: false)
        // Origin 0 keeps the 300 ms subtraction exact. 5.3 - 5 is not 0.3 in binary floating point.
        let origin = 0.0
        meter.ingest(reading: closed, timestamp: origin)
        #expect(!meter.isPaused)
        meter.ingest(reading: closed, timestamp: origin + 0.299)
        #expect(!meter.isPaused)
        meter.ingest(reading: closed, timestamp: origin + SilencePause.silenceDuration)
        #expect(meter.isPaused)

        let mark = WakeMark()
        meter.onWake = { mark.instant = ContinuousClock.now }
        let edge = ContinuousClock.now
        receiver.deliver(Array(repeating: 0.2, count: 480))
        // Sleep returns to the main run loop so the wake can clear isPaused. A yield does not.
        let deadline = edge + waitLimit(.milliseconds(200))
        while mark.instant == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(!meter.isPaused)
        let woke = mark.instant
        #expect(woke != nil)
        if let woke {
            #expect(edge.duration(to: woke) < timingBudget(.milliseconds(16)))
        }
        window.orderOut(nil)
    }
}

/// Created here so the receiver block is formed in a nonisolated context (design.md 12.3).
private nonisolated func makeSink(wake: MeterLinkWake) -> MeterSinkReceiver {
    MeterSinkReceiver.make(wake: wake)
}

private final class LinkTicks: NSObject {
    @objc func tick(_ link: CADisplayLink) {}
}

/// Written on the main actor when the link actually resumes.
private final class WakeMark: @unchecked Sendable {
    var instant: ContinuousClock.Instant?
}
