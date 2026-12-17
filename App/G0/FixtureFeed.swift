#if DEBUG
    import Carbon.HIToolbox
    import CoreGraphics
    import Foundation
    import HaloPlatform
    import Synchronization

    /// The `make g0` microphone (add-dictation-cleanup design.md D13): a recording streams the current fixture in
    /// 100 ms chunks at real time, each chunk after the 100 ms it covers, then silence until the recording ends. The
    /// real microphone is never opened.
    final class FixtureCapture: MicrophoneCapturing {
        let level = -20.0
        let meterReading = CaptureMeterReading(
            lowDBFS: -20, highDBFS: -20, gateOpened: false, gateOpen: true, digitalSilence: false)
        let events: AsyncStream<MicrophoneCaptureEvent>
        /// Kept so the event stream stays open; no device ever changes.
        private let eventsContinuation: AsyncStream<MicrophoneCaptureEvent>.Continuation
        private(set) var firstBufferHostTime: UInt64?
        /// The fixture the next recording plays, 16 kHz mono.
        var samples: [Float] = []
        private var feed: Task<Void, Never>?
        private var recording: AsyncStream<[Float]>.Continuation?

        init() {
            (events, eventsContinuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
        }

        func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {}
        func select(deviceUID: String?) {}
        func prepare() throws {}
        func start() throws { firstBufferHostTime = nil }
        func stop() { endRecording() }
        func pauseInput() { feed?.cancel() }

        func beginRecording() -> AsyncStream<[Float]> {
            endRecording()
            let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
            recording = continuation
            let chunks = Self.chunks(samples)
            feed = Task { [weak self] in
                let clock = ContinuousClock()
                let start = clock.now
                var index = 0
                while !Task.isCancelled {
                    try? await clock.sleep(until: start + .milliseconds(100 * (index + 1)))
                    guard !Task.isCancelled, let self else { return }
                    if firstBufferHostTime == nil { firstBufferHostTime = mach_absolute_time() }
                    let silence = [Float](repeating: 0, count: MicrophoneCapture.chunkSize)
                    continuation.yield(index < chunks.count ? chunks[index] : silence)
                    index += 1
                }
            }
            return stream
        }

        func endRecording() {
            feed?.cancel()
            feed = nil
            recording?.finish()
            recording = nil
        }

        /// Ends the recording one chunk after the release, as the legacy capture does, so the fixture's chunk that
        /// covers the release instant is sent (add-capture-hub D7).
        func finishRecording(through hostTime: UInt64) async {
            try? await Task.sleep(for: .milliseconds(100))
            endRecording()
        }

        /// The samples in `MicrophoneCapture.chunkSize` chunks, the last one padded with silence.
        static func chunks(_ samples: [Float]) -> [[Float]] {
            let size = MicrophoneCapture.chunkSize
            return stride(from: 0, to: samples.count, by: size).map { start in
                let chunk = Array(samples[start..<min(start + size, samples.count)])
                return chunk + [Float](repeating: 0, count: size - chunk.count)
            }
        }
    }

    /// The `make g0` key listener: `press()` and `release()` emit the Fn modifier change in process, the way the tap
    /// reports it. No CGEvent is created or posted, so no other app sees a key.
    nonisolated final class FixtureKeySource: KeyEventSource {
        let events: AsyncStream<KeyEvent>
        let workAdmission: DictationWorkAdmission?
        private let continuation: AsyncStream<KeyEvent>.Continuation
        private let held = Mutex(CGEventFlags())

        init(workAdmission: DictationWorkAdmission? = nil) {
            self.workAdmission = workAdmission
            (events, continuation) = AsyncStream.makeStream(of: KeyEvent.self)
        }

        func press() { emit(.maskSecondaryFn) }
        func release() { emit([]) }

        private func emit(_ flags: CGEventFlags) {
            held.withLock { $0 = flags }
            workAdmission?.willDeliverModifier(flags)
            let event = KeyEvent.flags(keyCode: CGKeyCode(kVK_Function), flags: flags, machTime: mach_absolute_time())
            if case .terminated = continuation.yield(event) {
                _ = workAdmission?.finishHandling(event)
            }
        }

        func start() throws {}
        func stop() {}
        func startKeyTap() {}
        func stopKeyTap() {}
        func currentFlags() -> CGEventFlags { held.withLock { $0 } }
    }
#endif
