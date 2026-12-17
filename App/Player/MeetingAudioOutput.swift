import AVFoundation
import Darwin
import HaloCore

/// Schedules equal-length chunks in order. Stop releases the audio graph before returning, so callers can wipe
/// buffers even when their completion handlers have not run.
@MainActor protocol MeetingAudioOutput: AnyObject {
    var rate: Float { get set }
    var playedFrames: Int? { get }
    var onInterruption: (@MainActor () -> Void)? { get set }
    func setVolume(_ volume: Float, for track: MeetingTrack)
    func schedule(
        me: AVAudioPCMBuffer, others: AVAudioPCMBuffer,
        finished: @escaping @MainActor @Sendable (MeetingTrack) -> Void
    ) throws
    func start() throws
    func stop()
}

/// Separate input gains feed a single pitch-preserving rate unit. Both players use the same start instant.
@MainActor final class MeetingEngineAudioOutput: MeetingAudioOutput {
    private struct Graph {
        let engine: AVAudioEngine
        let me: AVAudioPlayerNode
        let others: AVAudioPlayerNode
        let timePitch: AVAudioUnitTimePitch

        func player(for track: MeetingTrack) -> AVAudioPlayerNode { track == .me ? me : others }
    }

    private var graph: Graph?
    private var observer: (any NSObjectProtocol)?
    private let offlineFormat: AVAudioFormat?
    private var volumes: [MeetingTrack: Float] = [:]
    private var startRate: Float = 1
    var onInterruption: (@MainActor () -> Void)?

    init(offlineFormat: AVAudioFormat? = nil) { self.offlineFormat = offlineFormat }

    isolated deinit { stop() }

    var rate: Float = 1 {
        didSet { graph?.timePitch.rate = rate }
    }

    func setVolume(_ volume: Float, for track: MeetingTrack) {
        let gain = min(max(volume, 0), 1)
        volumes[track] = gain
        graph?.player(for: track).volume = gain
    }

    func schedule(
        me: AVAudioPCMBuffer, others: AVAudioPCMBuffer,
        finished: @escaping @MainActor @Sendable (MeetingTrack) -> Void
    ) throws {
        guard me.format == DecryptedAudio.format, others.format == me.format,
            me.frameLength > 0, me.frameLength == others.frameLength
        else { throw MeetingPlaybackError.invalidBuffer }

        let graph = try prepared(format: me.format)
        for (track, buffer) in [(MeetingTrack.me, me), (.others, others)] {
            graph.player(for: track).scheduleBuffer(
                buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack
            ) { _ in
                Task { @MainActor in finished(track) }
            }
        }
    }

    func start() throws {
        guard let graph else { throw MeetingPlaybackError.invalidBuffer }
        startRate = rate
        if !graph.engine.isRunning { try graph.engine.start() }
        // Offline rendering does not advance between the two play calls. With a hardware device, both starts
        // are scheduled far enough into the future that they enter the same output cycle.
        let time =
            offlineFormat == nil
            ? AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
            : nil
        graph.me.play(at: time)
        graph.others.play(at: time)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        graph?.me.stop()
        graph?.others.stop()
        graph?.engine.stop()
        graph = nil
    }

    var playedFrames: Int? {
        guard let graph, let renderTime = graph.me.lastRenderTime,
            let time = graph.me.playerTime(forNodeTime: renderTime)
        else { return nil }
        let device = offlineFormat == nil ? graph.engine.outputNode.presentationLatency : 0
        let heard =
            Double(time.sampleTime) - EngineAudioOutput.readAhead(rate: startRate)
            - device * time.sampleRate * Double(rate)
        return heard > 0 ? Int(heard) : nil
    }

    private func prepared(format: AVAudioFormat) throws -> Graph {
        if let graph { return graph }
        let engine = AVAudioEngine()
        let me = AVAudioPlayerNode()
        let others = AVAudioPlayerNode()
        let mixer = AVAudioMixerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.pitch = 0
        timePitch.rate = rate
        me.volume = volumes[.me] ?? 1
        others.volume = volumes[.others] ?? 1
        if let offlineFormat {
            try engine.enableManualRenderingMode(
                .offline, format: offlineFormat, maximumFrameCount: EngineAudioOutput.offlineQuantum)
        }
        for node in [me, others, mixer, timePitch] as [AVAudioNode] { engine.attach(node) }
        engine.connect(me, to: mixer, fromBus: 0, toBus: 0, format: format)
        engine.connect(others, to: mixer, fromBus: 0, toBus: 1, format: format)
        engine.connect(mixer, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
        let engineID = ObjectIdentifier(engine)
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.graph?.engine, ObjectIdentifier(current) == engineID else { return }
                self.onInterruption?()
            }
        }
        let graph = Graph(engine: engine, me: me, others: others, timePitch: timePitch)
        self.graph = graph
        return graph
    }

    /// Offline test hook. The test advances both nodes through the same actual mixer and rate unit.
    func renderOffline(frames: Int, rendered: (AVAudioPCMBuffer) -> Void) throws {
        guard let graph, let offlineFormat,
            let buffer = AVAudioPCMBuffer(pcmFormat: offlineFormat, frameCapacity: EngineAudioOutput.offlineQuantum)
        else { throw MeetingPlaybackError.invalidBuffer }
        var remaining = frames
        while remaining > 0 {
            let count = min(AVAudioFrameCount(remaining), EngineAudioOutput.offlineQuantum)
            guard try graph.engine.renderOffline(count, to: buffer) == .success else {
                throw MeetingPlaybackError.invalidBuffer
            }
            rendered(buffer)
            remaining -= Int(count)
        }
    }
}

enum MeetingPlaybackError: Error { case invalidBuffer }
