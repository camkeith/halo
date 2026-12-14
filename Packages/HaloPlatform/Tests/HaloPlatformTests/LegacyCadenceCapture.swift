import AVFoundation
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import HaloCore
import Synchronization

@testable import HaloPlatform

/// The old path of the synthetic paired check (add-capture-hub D12 item 1, task 9.2): a `MicrophoneCapturing` fed by
/// the same `SyntheticInput` cycles as the hub, that hands audio over the way the legacy `installTap` was measured to
/// (4,800-frame buffers, each handed over when full), converts and chunks it with the real `MicrophoneCapture`
/// helpers, and finishes with the old fixed 100 ms tail. It models the tap's delivery, not the tap itself (K6).
@MainActor
final class LegacyCadenceCapture: MicrophoneCapturing {
    /// Frames per handed-over buffer: 100 ms at 48 kHz, the measured tap cadence.
    nonisolated static let bufferFrames = 4_800

    /// The tap side: called on the input's thread, so it lives behind a lock.
    private final class Core: Sendable {
        struct State {
            var running = false
            var converter: AVAudioConverter?
            var sampleRate = 48_000.0
            var collected: [Float] = []
            var collectedHostTime: UInt64?
            var firstBufferHostTime: UInt64?
            var recording: AsyncStream<[Float]>.Continuation?
            var pending: [Float] = []
            var bufferSizes: [Int] = []
        }

        let state = Mutex(State())

        /// One IO cycle: collect it, and hand a buffer over each time 4,800 frames are collected.
        func receive(_ samples: [Float], hostTime: UInt64) {
            state.withLock { state in
                guard state.running else { return }
                let ticksPerFrame = Double(SyntheticInput.ticks(seconds: 1)) / state.sampleRate
                var offset = 0
                while offset < samples.count {
                    if state.collected.isEmpty {
                        state.collectedHostTime = hostTime + UInt64(Double(offset) * ticksPerFrame)
                    }
                    let take = min(LegacyCadenceCapture.bufferFrames - state.collected.count, samples.count - offset)
                    state.collected += samples[offset..<(offset + take)]
                    offset += take
                    if state.collected.count == LegacyCadenceCapture.bufferFrames { Self.handOver(&state) }
                }
            }
        }

        private static func handOver(_ state: inout State) {
            let frames = state.collected
            state.collected = []
            state.bufferSizes.append(frames.count)
            if state.firstBufferHostTime == nil { state.firstBufferHostTime = state.collectedHostTime }
            guard state.recording != nil, let converter = state.converter,
                let buffer = MicrophoneCapture.makeBuffer(channels: [frames], sampleRate: state.sampleRate)
            else { return }
            append(MicrophoneCapture.convert(buffer, using: converter), to: &state)
        }

        static func append(_ samples: [Float], to state: inout State) {
            guard let continuation = state.recording else { return }
            state.pending += samples
            while state.pending.count >= MicrophoneCapture.chunkSize {
                continuation.yield(Array(state.pending.prefix(MicrophoneCapture.chunkSize)))
                state.pending.removeFirst(MicrophoneCapture.chunkSize)
            }
        }
    }

    private let input: SyntheticInput
    private let core = Core()
    private var built = false
    let events: AsyncStream<MicrophoneCaptureEvent>

    init(input: SyntheticInput) {
        self.input = input
        events = AsyncStream { _ in }
    }

    var level: Double { MicrophoneCapture.floor }
    var meterReading: CaptureMeterReading { CaptureHub.emptyReading }
    var firstBufferHostTime: UInt64? { core.state.withLock { $0.firstBufferHostTime } }
    /// The frame count of every buffer handed over so far.
    var bufferSizes: [Int] { core.state.withLock { $0.bufferSizes } }

    func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {}
    func select(deviceUID: String?) {}

    func prepare() throws {
        guard !built else { return }
        let core = core
        let format = try input.build(deviceID: nil) { _ in
            { timeStamp, frameCount, list in
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
                guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                let samples = Array(UnsafeBufferPointer(start: data, count: Int(frameCount)))
                core.receive(samples, hostTime: timeStamp.pointee.mHostTime)
                return noErr
            }
        }
        guard let standard = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
            let converter = MicrophoneCapture.makeConverter(from: standard)
        else { throw MicrophoneCaptureError.noInputDevice }
        core.state.withLock { state in
            state.sampleRate = format.sampleRate
            state.converter = converter
        }
        built = true
    }

    func start() throws {
        try prepare()
        core.state.withLock { state in
            state.firstBufferHostTime = nil
            state.collected = []
            state.running = true
        }
        try input.start()
    }

    /// Like the legacy capture: ends the recording and tears the input down; the next `prepare()` builds it again.
    func stop() {
        endRecording()
        core.state.withLock { $0.running = false }
        input.tearDown()
        built = false
    }

    func pauseInput() {
        core.state.withLock { state in
            state.running = false
            state.collected = []
            if state.recording != nil, let converter = state.converter {
                state.pending += MicrophoneCapture.flush(converter)
                converter.reset()
            }
        }
        input.stop()
    }

    func beginRecording() -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
        core.state.withLock { state in
            state.recording?.finish()
            state.converter?.reset()
            state.pending = []
            state.recording = continuation
        }
        return stream
    }

    func endRecording() {
        core.state.withLock { state in
            guard let continuation = state.recording else { return }
            if let converter = state.converter {
                state.pending += MicrophoneCapture.flush(converter)
                converter.reset()
            }
            if !state.pending.isEmpty { continuation.yield(state.pending) }
            continuation.finish()
            state.recording = nil
            state.pending = []
        }
    }

    /// The old tail: 100 ms, then end (what `MicrophoneCapture.finishRecording(through:)` does).
    func finishRecording(through hostTime: UInt64) async {
        try? await Task.sleep(for: .milliseconds(100))
        endRecording()
    }
}

/// The speech seam for the paired check: `finish` returns at once, and every session's samples and the host time
/// its first chunk arrived are kept.
final class PairedTranscriber: Sendable {
    struct Session: Sendable {
        var firstChunkHostTime: UInt64?
        var samples: [Float] = []
    }

    private let state = Mutex<[UUID: Session]>([:])

    func session(_ id: UUID) -> Session? { state.withLock { $0[id] } }

    var transcriber: DictationTranscriber {
        DictationTranscriber(
            prewarm: { _, _ in },
            begin: { request in
                self.state.withLock { $0[request.sessionID] = Session() }
                return .ultra
            },
            append: { id, chunk in
                let now = mach_absolute_time()
                self.state.withLock { sessions in
                    if sessions[id]?.firstChunkHostTime == nil { sessions[id]?.firstChunkHostTime = now }
                    sessions[id]?.samples += chunk
                }
            },
            finish: { _ in
                Transcript(
                    text: "the quick brown fox", engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 2_000,
                    decodeMilliseconds: 1)
            },
            cancel: { _ in })
    }
}

/// The dictation rig on real time (task 9.2): the real `DictationController` with `SystemInsertionClock`, fake keys
/// stamped with the machine time they are sent at, the paired transcriber, and the rig's `TextInserter` over fake AX
/// and pasteboard (its own clock stays the instant fake, the same for both paths).
@MainActor
final class RealClockDictationRig {
    static let device = InputDevice(name: "Synthetic", uid: "A", transport: .builtIn)

    let suiteName = "io.github.camkeith.halo.tests.paired.\(UUID().uuidString)"
    let source = FakeKeySource()
    let hotkeys = FakeHotkeys()
    let world = World()
    let transcriber = PairedTranscriber()
    let capture: any MicrophoneCapturing
    private(set) var controller: DictationController!

    init(capture: any MicrophoneCapturing) {
        self.capture = capture
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = DictationSettings(defaults: defaults, globe: { .doNothing })
        // Cleanup is off, so the pair measures capture alone (add-dictation-cleanup).
        let cleanupSettings = CleanupSettings(defaults: defaults)
        cleanupSettings.enabled = false
        let ax = FakeTargetAX(world: world)
        ax.setFocus(focus(.native), pid: DictationRig.notes.pid)
        let inserter = TextInserter(
            accessibility: ax, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock, scope: { .full }, trusted: { _ in true },
            pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0))
        controller = DictationController(
            .init(
                source: source,
                hotkeys: { [hotkeys] onPress in
                    hotkeys.onPress = onPress
                    return hotkeys
                },
                shortcuts: .fixed(chords: [.pauseDictation: DictationRig.pauseChord]),
                settings: settings,
                capture: capture,
                microphoneAccess: { .granted },
                inputs: { InputEnvironment(defaultInput: Self.device, devices: [Self.device], lidClosed: false) },
                transcriber: transcriber.transcriber,
                cleaner: .passThrough,
                cleanupSettings: cleanupSettings,
                lowPower: { false },
                inserter: inserter,
                accessibility: ax,
                scope: { .full },
                trusted: { _ in true },
                frontmost: { DictationRig.notes },
                isActive: { false },
                voiceOverRunning: { false },
                announcer: .silent(clock: SystemInsertionClock()),
                clock: SystemInsertionClock(),
                timebase: .live,
                personalization: PersonalizationSettings(defaults: UserDefaults(suiteName: suiteName)!),
                commonWords: SpellCheckerCommonWords(
                    lookup: SpellLookup(languages: { ["en"] }, isCorrect: { _, _ in true }))
            ))
    }

    isolated deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    /// Presses Fn now; returns the machine time the event carries.
    @discardableResult func fnDown() -> UInt64 { key(down: true) }

    /// Releases Fn now; returns the machine time the event carries.
    @discardableResult func fnUp() -> UInt64 { key(down: false) }

    private func key(down: Bool) -> UInt64 {
        let bits = CGEventFlags.maskSecondaryFn
        source.flags = down ? source.flags.union(bits) : CGEventFlags(rawValue: source.flags.rawValue & ~bits.rawValue)
        let now = mach_absolute_time()
        source.send(.flags(keyCode: 63, flags: source.flags, machTime: now))
        return now
    }
}
