import Darwin
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// The synthetic paired regression check (add-capture-hub D12 item 1, tasks 9.3 and 9.4): the real
/// `DictationController` on real time, once over a `.dictation` client of a real `CaptureHub` and once over
/// `LegacyCadenceCapture`, both fed by paced `SyntheticInput`s (48 kHz mono, 512-frame cycles, a 48 ms simulated
/// start). 40 ABAB pairs cold and 40 warm (a `.standard` client already runs the hub's input), a 2 s utterance of
/// tone bursts per session. Writes one JSON line per session and a summary line from `PairedVerdict` to
/// `HALO_PAIRED_OUT`. Opt-in: runs only with `HALO_PAIRED_CAPTURE=1`, never in CI (K9).
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_PAIRED_CAPTURE"] == "1"))
@MainActor
struct PairedCaptureCheck {
    static let pairs = 40

    @Test func theHubIsNeverSlowerThanTheOldPath() async throws {
        let utterance = Utterance()
        let pacing = SyntheticInput.Pacing(framesPerCycle: 512, startDelay: .milliseconds(48))
        let hubInput = SyntheticInput(pacing: pacing, timedSignal: { utterance.value(at: $0) })
        let hub = CaptureHub(input: hubInput, timing: .standard, devices: HubRig.devices)
        let warmClient = hub.client()
        let hubCapture = TimedFinishCapture(hub.client(role: .dictation))
        let oldCapture = TimedFinishCapture(
            LegacyCadenceCapture(input: SyntheticInput(pacing: pacing, timedSignal: { utterance.value(at: $0) })))
        let rigs: [PairedVerdict.Path: RealClockDictationRig] = [
            .hub: RealClockDictationRig(capture: hubCapture), .old: RealClockDictationRig(capture: oldCapture),
        ]
        var settled: [PairedVerdict.Path: SettledLog] = [:]
        for (path, rig) in rigs {
            settled[path] = SettledLog(rig.controller.signals())
            rig.controller.startListening()
        }

        var samples: [PairedVerdict.Key: [Double]] = [:]
        var lines: [String] = []
        var recall = true
        for condition in PairedVerdict.Condition.allCases {
            for pair in 0..<Self.pairs {
                let order: [PairedVerdict.Path] = pair.isMultiple(of: 2) ? [.hub, .old] : [.old, .hub]
                for path in order {
                    let warm = condition == .warm && path == .hub ? warmClient : nil
                    let session = try await Self.dictate(
                        rig: rigs[path]!, capture: path == .hub ? hubCapture : oldCapture, warm: warm,
                        settled: settled[path]!, utterance: utterance)
                    let metrics: [(PairedVerdict.Metric, Double)] =
                        [
                            (.keyToAudioMs, session.keyToAudioMs), (.keyToDeliveredMs, session.keyToDeliveredMs),
                            (.endToInsertMs, session.endToInsertMs),
                        ] + (path == .hub ? [(.finishMs, session.finishMs)] : [])
                    for (metric, value) in metrics {
                        samples[PairedVerdict.Key(path, condition, metric), default: []].append(value)
                    }
                    if path == .hub, !(session.firstBurst && session.lastBurst) { recall = false }
                    let finish = path == .hub ? ",\"finishMs\":\(Self.format(session.finishMs))" : ""
                    lines.append(
                        "{\"path\":\"\(path.rawValue)\",\"condition\":\"\(condition.rawValue)\",\"pair\":\(pair),"
                            + "\"keyToAudioMs\":\(Self.format(session.keyToAudioMs)),"
                            + "\"keyToDeliveredMs\":\(Self.format(session.keyToDeliveredMs)),"
                            + "\"endToInsertMs\":\(Self.format(session.endToInsertMs))\(finish),"
                            + "\"firstBurst\":\(session.firstBurst),\"lastBurst\":\(session.lastBurst)}")
                }
            }
        }

        let verdict = PairedVerdict(samples, mode: .synthetic)
        let summary = verdict.jsonLine(extra: [("recall", recall ? "\"pass\"" : "\"fail\"")])
        lines.append(summary)
        if let path = ProcessInfo.processInfo.environment["HALO_PAIRED_OUT"] {
            try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        print(summary)
        #expect(verdict.passed, "failed rules: \(verdict.failures)")
        #expect(recall, "a hub session lost its first or last burst")
    }

    /// The paced input's cycle rate: 512-frame cycles at 48 kHz arrive 93.75 times a second. The rate is taken
    /// over the whole run, first to last arrival, so one late arrival under load moves it by a fraction of a cycle
    /// instead of adding or dropping a cycle in a fixed window (K9: only this opt-in check counts cycles per second).
    @Test func thePacedInputRunsAtTheDeviceRate() async throws {
        let arrivals = Locked<[UInt64]>([])
        let input = SyntheticInput(pacing: SyntheticInput.Pacing())
        _ = try input.build(deviceID: nil) { _ in
            { _, _, _ in
                arrivals.append(mach_absolute_time())
                return noErr
            }
        }
        try input.start()
        try await Task.sleep(for: .milliseconds(1_500))
        input.tearDown()
        let times = arrivals.value
        let first = try #require(times.first)
        let last = try #require(times.last)
        try #require(times.count > 100)
        let rate = Double(times.count - 1) / (milliseconds(from: first, to: last) / 1_000)
        #expect(abs(rate - 93.75) <= 1, "\(rate) cycles per second")
    }

    // MARK: One session

    struct Session {
        var keyToAudioMs: Double
        var keyToDeliveredMs: Double
        var endToInsertMs: Double
        var finishMs: Double
        var firstBurst: Bool
        var lastBurst: Bool
    }

    /// One push-to-talk dictation: the utterance starts at key-down, the key is released when it ends.
    static func dictate(
        rig: RealClockDictationRig, capture: TimedFinishCapture, warm: CaptureClient?, settled: SettledLog,
        utterance: Utterance
    ) async throws -> Session {
        if let warm {
            try warm.start()
            // Past the simulated 48 ms start, so the input is running at key-down.
            try await Task.sleep(for: .milliseconds(150))
        }
        let begin = mach_absolute_time()
        utterance.begin(at: begin)
        let keyDown = rig.fnDown()
        let id = try await wait("listening") { () -> UUID? in
            if case .listening(_, let id) = rig.controller.state { id } else { nil }
        }
        let firstChunk = try await wait("first chunk") { rig.transcriber.session(id)?.firstChunkHostTime }
        let firstSample = try #require(capture.firstBufferHostTime)
        let left = Utterance.length - milliseconds(from: begin, to: mach_absolute_time())
        if left > 0 { try await Task.sleep(for: .microseconds(Int(left * 1_000))) }
        rig.fnUp()
        let endToInsert = try await wait("inserted") { settled.endToInsert[id] }
        let audio = try #require(rig.transcriber.session(id)?.samples)
        warm?.stop()
        // The controller releases and prepares its capture after the finish; the hub stops its idle input.
        try await Task.sleep(for: .milliseconds(300))
        return Session(
            keyToAudioMs: milliseconds(from: keyDown, to: firstSample),
            keyToDeliveredMs: milliseconds(from: keyDown, to: firstChunk),
            endToInsertMs: Double(endToInsert), finishMs: capture.lastFinishMs ?? .infinity,
            firstBurst: utterance.heard(burst: 0, in: audio, firstSample: firstSample),
            lastBurst: utterance.heard(burst: Utterance.bursts - 1, in: audio, firstSample: firstSample))
    }

    /// Polls `value` every 5 ms until it is non-nil (the metrics are stamped where they happen, so the poll only
    /// decides when to read them); throws after 5 s.
    static func wait<Value>(_ what: String, _ value: () -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let value = value() { return value }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PairedCheckError.timedOut(what)
    }

    static func format(_ ms: Double) -> String { String(format: "%.2f", ms) }
}

enum PairedCheckError: Error {
    case timedOut(String)
}

/// The test utterance, anchored at a key-down: 8 tone bursts of 150 ms (440 Hz, amplitude 0.5), each starting
/// 100 ms into its 250 ms slot, so the first starts 100 ms after the key-down and the last ends at 2 s, the
/// key release.
final class Utterance: Sendable {
    static let bursts = 8
    static let slot = 250.0
    static let onset = 100.0
    /// Milliseconds from key-down to the release.
    static let length = 2_000.0

    /// The key-down host time of the current utterance; 0 before the first.
    private let start = Atomic<UInt64>(0)

    func begin(at hostTime: UInt64) { start.store(hostTime, ordering: .releasing) }

    /// The input signal at `hostTime`.
    func value(at hostTime: UInt64) -> Float {
        let start = start.load(ordering: .acquiring)
        guard start != 0, hostTime >= start else { return 0 }
        let ms = milliseconds(from: start, to: hostTime)
        guard ms < Self.length, ms.truncatingRemainder(dividingBy: Self.slot) >= Self.onset else { return 0 }
        return Float(0.5 * sin(2 * Double.pi * 440 * ms / 1_000))
    }

    /// Whether at least 80 % of burst `index` is in `audio` (16 kHz, its first sample at `firstSample`) above
    /// -20 dBFS.
    func heard(burst index: Int, in audio: [Float], firstSample: UInt64) -> Bool {
        let start = start.load(ordering: .acquiring)
        let offset = milliseconds(from: firstSample, to: start)
        let from = offset + Double(index) * Self.slot + Self.onset
        let to = offset + Double(index + 1) * Self.slot
        let lower = max(0, Int((from * 16).rounded()))
        let upper = min(audio.count, Int((to * 16).rounded()))
        guard upper > lower, Double(upper - lower) >= 0.8 * (to - from) * 16 else { return false }
        return dbfs(audio[lower..<upper]) > -20
    }
}

/// Forwards to a capture and times each `finishRecording(through:)` call to the stream's end.
@MainActor
final class TimedFinishCapture: MicrophoneCapturing {
    private let inner: any MicrophoneCapturing
    private(set) var lastFinishMs: Double?

    init(_ inner: any MicrophoneCapturing) { self.inner = inner }

    var level: Double { inner.level }
    var meterReading: CaptureMeterReading { inner.meterReading }
    var events: AsyncStream<MicrophoneCaptureEvent> { inner.events }
    var firstBufferHostTime: UInt64? { inner.firstBufferHostTime }
    func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) { inner.setGateOpenedHook(hook) }
    func select(deviceUID: String?) { inner.select(deviceUID: deviceUID) }
    func prepare() throws { try inner.prepare() }
    func start() throws { try inner.start() }
    func stop() { inner.stop() }
    func pauseInput() { inner.pauseInput() }
    func beginRecording() -> AsyncStream<[Float]> { inner.beginRecording() }
    func endRecording() { inner.endRecording() }

    func finishRecording(through hostTime: UInt64) async {
        let begin = mach_absolute_time()
        await inner.finishRecording(through: hostTime)
        lastFinishMs = milliseconds(from: begin, to: mach_absolute_time())
    }
}

/// Each settled session's `endToInsertMilliseconds`, as the controller measured it.
@MainActor
final class SettledLog {
    private(set) var endToInsert: [UUID: Int] = [:]
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<DictationSignal>) {
        task = Task { [weak self] in
            for await signal in stream {
                if case .settled(let id, .inserted, let ms?, _, _) = signal { self?.endToInsert[id] = ms }
            }
        }
    }

    isolated deinit { task?.cancel() }
}
