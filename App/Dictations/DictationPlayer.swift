import AVFoundation
import HaloCore
import Observation

/// Where replay's audio goes. The live output is an `AVAudioEngine`; tests inject a recorder so no engine starts.
@MainActor protocol DictationAudioOutput: AnyObject {
    /// Starts `buffer` from its first frame; `finished` runs on the main actor once it has played to the end.
    func play(_ buffer: AVAudioPCMBuffer, finished: @escaping @MainActor () -> Void) throws
    func pause()
    func resume() throws
    func stop()
    /// Seconds of the current buffer played so far; nil when nothing is playing.
    var playedSeconds: Double? { get }
}

/// Replays a stored dictation (add-dictation-history D8). The decrypted samples stay in one in-memory
/// `AVAudioPCMBuffer` at 16 kHz mono Float32; there is no audio file and no temporary file. `position` is redrawn
/// at 10 Hz only while playing; `spokenPosition` (whole seconds, for the accessibility value) changes at most twice
/// a second. Callers stop it on selection change, window close and the history sink's `willCapture`.
@MainActor @Observable final class DictationPlayer {
    /// The dictation whose audio is loaded, playing or paused.
    private(set) var loadedID: String?
    private(set) var isPlaying = false
    /// Seconds played, for the Martian Mono position.
    private(set) var position = 0.0
    /// Whole seconds played, for VoiceOver.
    private(set) var spokenPosition = 0
    /// The loaded audio's length in seconds.
    private(set) var duration = 0.0

    @ObservationIgnored private let output: any DictationAudioOutput
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Seconds since the last `spokenPosition` change, counted in ticks.
    @ObservationIgnored private var sinceSpoken = Duration.zero
    /// Bumped on every load and stop, so a late completion of an earlier buffer does nothing, and a play still
    /// reading its audio can tell that the player stopped meanwhile.
    @ObservationIgnored private(set) var generation = 0

    static let tick = Duration.milliseconds(100)
    static let spokenInterval = Duration.milliseconds(500)

    init(output: any DictationAudioOutput = EngineAudioOutput(), clock: any Clock<Duration> = ContinuousClock()) {
        self.output = output
        self.clock = clock
    }

    /// One buffer of 16 kHz mono Float32 holding `samples`; nil for no samples.
    static func buffer(from samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechAudioFormat.sampleRate), channels: 1,
                interleaved: false),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = buffer.floatChannelData?[0]
        else { return nil }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    /// Plays dictation `id`. When `id` is loaded and paused it resumes; otherwise it replaces what was loaded.
    func play(id: String, samples: [Float]) {
        if loadedID == id, !isPlaying {
            do {
                try output.resume()
            } catch {
                fail()
                return
            }
            isPlaying = true
            startTicker()
            return
        }
        stop()
        guard let buffer = Self.buffer(from: samples) else { return }
        generation += 1
        let current = generation
        do {
            try output.play(buffer) { [weak self] in self?.finished(generation: current) }
        } catch {
            fail()
            return
        }
        loadedID = id
        duration = Double(samples.count) / Double(SpeechAudioFormat.sampleRate)
        isPlaying = true
        HaloLog.app.notice("history playback start")
        startTicker()
    }

    /// Pauses, keeping the position.
    func pause() {
        guard isPlaying else { return }
        output.pause()
        isPlaying = false
        ticker?.cancel()
        ticker = nil
    }

    /// Stops and unloads; the position returns to zero.
    func stop() {
        ticker?.cancel()
        ticker = nil
        generation += 1
        if loadedID != nil {
            output.stop()
            HaloLog.app.notice("history playback stop")
        }
        loadedID = nil
        isPlaying = false
        position = 0
        spokenPosition = 0
        duration = 0
        sinceSpoken = .zero
    }

    private func fail() {
        HaloLog.app.error("history playback failed reason=output")
        stop()
    }

    private func finished(generation finished: Int) {
        guard finished == generation else { return }
        stop()
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: Self.tick, tolerance: nil) } catch { return }
                self?.advance()
            }
        }
    }

    private func advance() {
        guard isPlaying, let played = output.playedSeconds else { return }
        position = min(played, duration)
        sinceSpoken += Self.tick
        let whole = Int(position)
        if whole != spokenPosition, sinceSpoken >= Self.spokenInterval {
            spokenPosition = whole
            sinceSpoken = .zero
        }
    }
}

/// The live output: an `AVAudioPlayerNode` on an `AVAudioEngine`, connected to the main mixer, which converts the
/// 16 kHz mono buffer to the output device's rate. The engine runs only while something is loaded.
@MainActor final class EngineAudioOutput: DictationAudioOutput {
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?

    func play(_ buffer: AVAudioPCMBuffer, finished: @escaping @MainActor () -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
        engine.prepare()
        try engine.start()
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in finished() }
        }
        node.play()
        self.engine = engine
        self.node = node
    }

    func pause() {
        node?.pause()
    }

    func resume() throws {
        guard let engine, let node else { return }
        if !engine.isRunning { try engine.start() }
        node.play()
    }

    func stop() {
        node?.stop()
        engine?.stop()
        node = nil
        engine = nil
    }

    var playedSeconds: Double? {
        guard let node, let renderTime = node.lastRenderTime, let time = node.playerTime(forNodeTime: renderTime)
        else { return nil }
        return Double(time.sampleTime) / time.sampleRate
    }
}
