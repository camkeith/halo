import AppKit
import HaloPlatform
import HaloUI
import QuartzCore

/// Display link for the live meter (design.md 12.3).
///
/// Pauses after 300 ms below the gate. The sink receiver, created in a nonisolated function, signals
/// `MeterLinkWake` on the gate-open edge, and that waiter clears `isPaused` on the main actor.
@MainActor final class IslandMeterLink {
    let wake = MeterLinkWake()
    var onWake: (() -> Void)?

    private var silence = SilencePause()
    private var link: CADisplayLink?
    private var receiver: MeterSinkReceiver?
    private var waiterStarted = false

    var isPaused: Bool { link?.isPaused ?? true }
    var silencePaused: Bool { silence.isPaused }
    var hasLink: Bool { link != nil }
    var sink: MeterSinkReceiver? { receiver }

    /// Retains the sink receiver whose block was created by `MeterSinkReceiver.make`.
    func connect(_ receiver: MeterSinkReceiver) {
        self.receiver = receiver
    }

    /// Starts the semaphore waiter. Call once, after `connect`.
    func startWaiter() {
        guard !waiterStarted else { return }
        waiterStarted = true
        wake.start { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyWake() }
            }
        }
    }

    func attach(to view: NSView, target: AnyObject, selector: Selector) {
        guard link == nil else { return }
        let link = view.displayLink(target: target, selector: selector)
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        self.link = link
    }

    func setFrameCap(_ cap: Float) {
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: cap, preferred: cap)
    }

    func pause() { link?.isPaused = true }

    func unpause() { link?.isPaused = false }

    /// One synthetic or live meter sample. Returns true when the link is paused after the sample.
    @discardableResult
    func ingest(reading: CaptureMeterReading, timestamp: TimeInterval) -> Bool {
        silence.update(gateOpen: reading.gateOpen, gateOpened: reading.gateOpened, now: timestamp)
        if silence.isPaused {
            link?.isPaused = true
            return true
        }
        return false
    }

    private func applyWake() {
        silence = SilencePause()
        link?.isPaused = false
        onWake?()
    }
}
