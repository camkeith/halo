import AVFoundation
import AppKit
import HaloCore
import HaloUI
import Observation

/// Where the transcript player's audio goes (add-transcript-player D8). The live output is an `AVAudioEngine`; tests
/// inject a recorder so no engine starts.
@MainActor protocol TranscriptAudioOutput: AnyObject {
    /// Plays `buffer` (the recording from `startFrame` on); `finished` runs on the main actor once it has played out.
    func play(_ buffer: AVAudioPCMBuffer, startFrame: Int, finished: @escaping @MainActor () -> Void) throws
    /// Pauses the node and the engine, releasing the output device.
    func pause()
    /// Stops and releases the engine.
    func stop()
    /// The time-pitch rate; pitch stays unchanged.
    var rate: Float { get set }
    /// Frames of the recording heard since the last `play`, in recording time at any rate; nil when not rendering and
    /// until the first of them leaves the output (the time pitch's and the device's latency).
    var playedFrames: Int? { get }
    /// Called when the output's configuration changed (headphones unplugged); the player pauses.
    var onInterruption: (@MainActor () -> Void)? { get set }
}

/// The app's one transcript player (add-transcript-player D8), replacing add-dictation-history's `DictationPlayer`.
/// It owns the loaded recording (`DecryptedAudio`), the position, the speed per kind, the envelope and the word
/// timeline, and serves the HaloUI player row as its `TranscriptPlaybackSource`. Seeking schedules the recording from
/// the target frame; speed changes apply live through the time pitch unit. At the end it returns to the start, paused.
/// `willCapture` pauses and keeps the position; a detail change, window close, lock, delete or audio removal unloads,
/// which zeroes the samples.
@MainActor @Observable final class TranscriptPlayer {
    private(set) var loadedID: String?
    private(set) var kind: PlaybackKind = .dictation
    private(set) var isPlaying = false
    /// Highlighting is on: playing, or paused after the start (D12).
    private(set) var isEngaged = false
    /// Seconds into the recording, polled at 10 Hz while playing and cached while not (D8).
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var speed: PlaybackSpeed = .normal
    /// A word click while idle or paused armed Play there (D12).
    private(set) var armedFromWord = false
    /// Bumped by every seek, so the reading text follows again (D12).
    private(set) var seeks = 0
    /// Bumped when the envelope or the timeline changes.
    private(set) var version = 0
    private(set) var envelope: WaveformEnvelope?
    private(set) var timeline: WordTimeline?

    @ObservationIgnored private(set) var audio: DecryptedAudio?
    @ObservationIgnored private var output: any TranscriptAudioOutput
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var segmentStart = 0
    @ObservationIgnored private var lastPoll = ContinuousClock.now
    /// The scheduled segment is being heard, so the position may be interpolated between polls.
    @ObservationIgnored private var heard = false
    @ObservationIgnored private let sleepCenter: NotificationCenter
    @ObservationIgnored private var sleepObserver: (any NSObjectProtocol)?
    /// The drag that is running paused the audio, so its end plays on; any other pause clears it.
    @ObservationIgnored private var resumeAfterScrub = false
    /// Called after playback stopped by itself or by a pause, so the owner can let go of audio nobody is looking at.
    @ObservationIgnored var prepareToPlay: @MainActor () -> Bool = { true }
    @ObservationIgnored var stopped: @MainActor () -> Void = {}
    /// Positions of recently shown recordings, for this app session only (50 entries).
    @ObservationIgnored private var memory: [(id: String, position: Double)] = []
    /// Bumped on every schedule and unload, so a late completion of an earlier segment does nothing.
    @ObservationIgnored private(set) var generation = 0

    static let tick = Duration.milliseconds(100)
    static let memoryLimit = 50

    init(
        output: any TranscriptAudioOutput = EngineAudioOutput(), clock: any Clock<Duration> = ContinuousClock(),
        defaults: UserDefaults = .standard, sleepCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.sleepCenter = sleepCenter
        self.output = output
        self.clock = clock
        self.defaults = defaults
        // The chip and Slower and Faster start from the remembered speed before anything is loaded.
        speed = PlaybackSpeed(storedValue: defaults.object(forKey: PlaybackKind.dictation.speedDefaultsKey) as? Double)
        self.output.onInterruption = { [weak self] in self?.pause() }
        sleepObserver = sleepCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    isolated deinit {
        if let sleepObserver { sleepCenter.removeObserver(sleepObserver) }
    }

    // MARK: Loading

    /// Loads `audio` for item `id`, paused at its remembered position, at the kind's remembered speed. Replaces and
    /// zeroes whatever was loaded.
    func load(id: String, kind: PlaybackKind, audio: DecryptedAudio) {
        unload()
        loadedID = id
        self.kind = kind
        self.audio = audio
        duration = audio.duration
        speed = PlaybackSpeed(storedValue: defaults.object(forKey: kind.speedDefaultsKey) as? Double)
        output.rate = Float(speed.rate)
        position = memory.first { $0.id == id }?.position ?? 0
        isEngaged = position > 0
    }

    /// Unloads and zeroes the samples; the position is remembered for this session.
    func unload() {
        ticker?.cancel()
        ticker = nil
        generation += 1
        resumeAfterScrub = false
        if let loadedID {
            remember(loadedID, position)
            output.stop()
            HaloLog.app.notice("history playback stop")
        }
        audio?.unload()
        audio = nil
        loadedID = nil
        isPlaying = false
        isEngaged = false
        armedFromWord = false
        position = 0
        duration = 0
        envelope = nil
        timeline = nil
        version += 1
    }

    func setEnvelope(_ envelope: WaveformEnvelope, for id: String) {
        guard id == loadedID else { return }
        self.envelope = envelope
        version += 1
    }

    func setTimeline(_ timeline: WordTimeline?, for id: String) {
        guard id == loadedID, timeline != self.timeline else { return }
        self.timeline = timeline
        version += 1
    }

    // MARK: Transport

    func play() {
        guard let audio, !isPlaying, prepareToPlay() else { return }
        if position >= duration - 0.01 { position = 0 }
        guard schedule(from: position, audio: audio) else { return }
        isPlaying = true
        isEngaged = true
        armedFromWord = false
        HaloLog.app.notice("history playback start")
        startTicker()
    }

    /// Pauses, keeping the position. During a drag on the contour it also keeps the audio paused when the drag ends, so
    /// a dictation that starts meanwhile never hears it.
    func pause() {
        resumeAfterScrub = false
        guard isPlaying else { return }
        poll()
        output.pause()
        isPlaying = false
        ticker?.cancel()
        ticker = nil
        generation += 1
        if let loadedID { remember(loadedID, position) }
        stopped()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    /// Moves to `seconds`; plays on from there when playing.
    func seek(to seconds: Double) {
        guard let audio else { return }
        position = min(max(seconds, 0), duration)
        lastPoll = .now
        seeks += 1
        // While paused an engaged player keeps its tint and moves its played prefix; an idle one stays plain (D12).
        if isPlaying, !schedule(from: position, audio: audio) { stopAtEnd() }
    }

    /// Moves by `delta` seconds (the skips).
    func skip(by delta: Double) {
        seek(to: position + delta)
    }

    /// A word click: seek to its start and play (`play`), or move only the playhead and arm Play (D12). A paused,
    /// engaged player updates its played prefix; an idle one stays plain until Play.
    func seekToWord(at seconds: Double, play: Bool) {
        seek(to: seconds)
        if play {
            if !isPlaying { self.play() }
        } else if !isPlaying {
            armedFromWord = true
        }
    }

    /// A drag on the contour: audio pauses during it and resumes after if it was playing.
    func scrubbing(_ active: Bool) {
        if active {
            let wasPlaying = isPlaying
            pause()
            resumeAfterScrub = wasPlaying
        } else if resumeAfterScrub {
            resumeAfterScrub = false
            play()
        }
    }

    func setSpeed(_ speed: PlaybackSpeed) {
        self.speed = speed
        output.rate = Float(speed.rate)
        defaults.set(speed.rate, forKey: kind.speedDefaultsKey)
    }

    func faster() { setSpeed(speed.faster()) }
    func slower() { setSpeed(speed.slower()) }

    /// Reset Settings: every kind plays at 1× again (D2).
    func resetSpeeds() {
        for kind in PlaybackKind.allCases { defaults.removeObject(forKey: kind.speedDefaultsKey) }
        speed = .normal
        output.rate = Float(speed.rate)
    }

    // MARK: Position

    /// Steps back smaller than this are jitter (the output renders in buffers), not a move (D10).
    private static let jitter = 0.05

    /// The position interpolated between polls while playing (`polled + elapsed × rate`), for the display link. It
    /// waits at the start of a segment until that segment is heard.
    var smoothPosition: Double {
        guard isPlaying, heard else { return position }
        let elapsed = (ContinuousClock.now - lastPoll) / .seconds(1)
        return min(position + max(elapsed, 0) * speed.rate, duration)
    }

    private func schedule(from seconds: Double, audio: DecryptedAudio) -> Bool {
        generation += 1
        let current = generation
        let frame = min(Int(seconds * Double(SpeechAudioFormat.sampleRate)), max(audio.frameCount - 1, 0))
        guard let buffer = audio.buffer(from: frame) else { return false }
        do {
            try output.play(buffer, startFrame: frame) { [weak self] in self?.finished(generation: current) }
        } catch {
            HaloLog.app.error("history playback failed reason=output")
            return false
        }
        segmentStart = frame
        lastPoll = .now
        heard = false
        return true
    }

    private func finished(generation finished: Int) {
        guard finished == generation else { return }
        stopAtEnd()
    }

    /// The end: back to the start, paused, with the tint off (D8).
    private func stopAtEnd() {
        ticker?.cancel()
        ticker = nil
        generation += 1
        output.pause()
        isPlaying = false
        isEngaged = false
        position = 0
        if let loadedID { remember(loadedID, 0) }
        stopped()
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: Self.tick, tolerance: nil) } catch { return }
                self?.poll()
            }
        }
    }

    private func poll() {
        guard isPlaying, let played = output.playedFrames else { return }
        let polled = min(Double(segmentStart + played) / Double(SpeechAudioFormat.sampleRate), duration)
        let shown = smoothPosition
        position = polled < shown && shown - polled < Self.jitter ? shown : polled
        lastPoll = .now
        heard = true
    }

    private func remember(_ id: String, _ seconds: Double) {
        memory.removeAll { $0.id == id }
        guard seconds > 0 else { return }
        memory.insert((id, seconds), at: 0)
        if memory.count > Self.memoryLimit { memory.removeLast(memory.count - Self.memoryLimit) }
    }
}

extension TranscriptPlayer: TranscriptPlaybackSource {
    var playbackPosition: Double { smoothPosition }

    func waveformLevels(columns: Int) -> [Double] {
        guard let envelope, columns > 0 else { return [] }
        return envelope.columns(width: Double(columns), pointsPerColumn: 1).map { WaveformEnvelope.level($0) }
    }

    func rulerTicks(width: Double) -> [PlayerTick] {
        TimeRuler.ticks(duration: duration, width: width).map {
            PlayerTick(x: $0.x, isMajor: $0.isMajor, label: $0.label)
        }
    }

    func spokenWords(near seconds: Double) -> [String] {
        guard let timeline, timeline.isUsable else { return [] }
        return timeline.words(near: Self.milliseconds(seconds))
    }

    func readingHighlight(at seconds: Double) -> ReadingHighlight? {
        guard let timeline, timeline.isUsable else { return nil }
        let milliseconds = Self.milliseconds(seconds)
        let current = timeline.current(at: milliseconds)
        return ReadingHighlight(
            playedUpperBound: timeline.playedUpperBound(at: milliseconds),
            current: current.map { timeline.entries[$0].range },
            currentMilliseconds: current.map {
                timeline.entries[$0].endMilliseconds - timeline.entries[$0].startMilliseconds
            }
                ?? 0)
    }

    func wordStart(at location: Int) -> Double? {
        guard let timeline, timeline.isUsable else { return nil }
        let index =
            timeline.entry(containing: location) ?? (location > 0 ? timeline.entry(containing: location - 1) : nil)
        return index.map { Double(timeline.entries[$0].startMilliseconds) / 1000 }
    }

    func wordStart(from seconds: Double, forward: Bool) -> Double? {
        guard let timeline, timeline.isUsable else { return nil }
        let milliseconds = Self.milliseconds(seconds)
        return (forward ? timeline.start(after: milliseconds) : timeline.start(before: milliseconds))
            .map { Double($0) / 1000 }
    }

    /// Rounded, because `Int(1.001 * 1000)` is 1000: a word's own start must find that word.
    private static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
}

/// The live output: `AVAudioPlayerNode` → `AVAudioUnitTimePitch` (pitch 0) → main mixer, which converts 16 kHz mono
/// to the device rate once (D8). The engine runs only while playing; pause pauses the engine and releases the device.
/// The player node counts source frames before the time pitch, so `playedFrames` is recording time at any rate.
@MainActor final class EngineAudioOutput: TranscriptAudioOutput {
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var timePitch: AVAudioUnitTimePitch?
    private var observer: NSObjectProtocol?
    /// Tests render offline into this format, with no device (PlayerPositionRenderTests).
    private let offlineFormat: AVAudioFormat?
    static let offlineQuantum: AVAudioFrameCount = 256
    var onInterruption: (@MainActor () -> Void)?

    init(offlineFormat: AVAudioFormat? = nil) {
        self.offlineFormat = offlineFormat
    }

    var rate: Float = 1 {
        didSet { timePitch?.rate = rate }
    }
    /// The rate the playing segment started at, which sets how far the time pitch reads ahead.
    private var startRate: Float = 1

    func play(_ buffer: AVAudioPCMBuffer, startFrame: Int, finished: @escaping @MainActor () -> Void) throws {
        let (engine, node) = try prepared(format: buffer.format)
        node.stop()
        // Without it the unit plays what it had read before the seek, and after a speed change the node's count is off
        // by up to seconds.
        timePitch?.reset()
        startRate = rate
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in finished() }
        }
        if !engine.isRunning { try engine.start() }
        node.play()
    }

    private func prepared(format: AVAudioFormat) throws -> (AVAudioEngine, AVAudioPlayerNode) {
        if let engine, let node { return (engine, node) }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.pitch = 0
        timePitch.rate = rate
        if let offlineFormat {
            try engine.enableManualRenderingMode(
                .offline, format: offlineFormat, maximumFrameCount: Self.offlineQuantum)
        }
        engine.attach(node)
        engine.attach(timePitch)
        engine.connect(node, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onInterruption?() }
        }
        self.engine = engine
        self.node = node
        self.timePitch = timePitch
        return (engine, node)
    }

    /// Renders `frames` output frames offline, one quantum at a time, and hands each to `rendered` (tests only).
    func renderOffline(frames: Int, rendered: (AVAudioPCMBuffer) -> Void = { _ in }) throws {
        guard let engine, let format = offlineFormat,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.offlineQuantum)
        else { return }
        var left = frames
        while left > 0 {
            let count = min(AVAudioFrameCount(left), Self.offlineQuantum)
            _ = try engine.renderOffline(count, to: buffer)
            rendered(buffer)
            left -= Int(count)
        }
    }

    func pause() {
        node?.pause()
        engine?.pause()
    }

    func stop() {
        node?.stop()
        engine?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        node = nil
        timePitch = nil
        engine = nil
    }

    var playedFrames: Int? {
        guard let node, let renderTime = node.lastRenderTime, let time = node.playerTime(forNodeTime: renderTime)
        else { return nil }
        // The output device's own latency; Bluetooth adds 150 ms and more.
        let device = offlineFormat == nil ? engine?.outputNode.presentationLatency ?? 0 : 0
        let heard =
            Double(time.sampleTime) - Self.readAhead(rate: startRate) - device * time.sampleRate * Double(rate)
        return heard > 0 ? Int(heard) : nil
    }

    /// How many recording frames the time pitch holds between the node and its output. The unit reports a latency of 0,
    /// so this is measured (PlayerPositionRenderTests): about 61 ms of the recording at 1× and 120 ms at 3×.
    static func readAhead(rate: Float) -> Double { 512 + 470 * Double(rate) }
}
