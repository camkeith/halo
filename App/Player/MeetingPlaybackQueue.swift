import AVFoundation
import HaloCore
import HaloData

protocol MeetingPlaybackReading: Sendable {
    var sampleCount: Int { get }
    func read(track: MeetingTrack, at start: Int, count: Int) async throws -> DecryptedSamples
}

extension MeetingPlaybackAudio: MeetingPlaybackReading {}

/// Owns one playback run and the buffers loaned to its two output nodes. All lease changes happen on the main actor.
@MainActor final class MeetingPlaybackQueue {
    private struct Pair {
        let me: DecryptedSamples
        let others: DecryptedSamples
        var released: Set<MeetingTrack> = []

        func wipe() {
            me.zero()
            others.zero()
        }
    }

    static let queueLimit = 10
    private let output: any MeetingAudioOutput
    private var source: (any MeetingPlaybackReading)?
    private var pending: [Int: Pair] = [:]
    private var readingMe: DecryptedSamples?
    private var refill: Task<Void, Never>?
    private var generation = 0
    private var startFrame = 0
    private var nextFrame = 0
    private var started = false
    var onEnd: (@MainActor () -> Void)?
    var onFailure: (@MainActor () -> Void)?
    var onInterruption: (@MainActor (Int?) -> Void)?

    init(output: any MeetingAudioOutput = MeetingEngineAudioOutput()) {
        self.output = output
        output.onInterruption = { [weak self] in
            guard let self else { return }
            let frame = self.playhead
            self.stop()
            self.onInterruption?(frame)
        }
    }

    isolated deinit { stop() }

    var rate: Float {
        get { output.rate }
        set { output.rate = newValue }
    }

    func setVolume(_ volume: Float, for track: MeetingTrack) { output.setVolume(volume, for: track) }

    /// In source samples, including the seek offset. Nil until output has reached the first frame.
    var playhead: Int? {
        guard let source, let played = output.playedFrames else { return nil }
        return min(startFrame + played, source.sampleCount)
    }

    func play(_ source: any MeetingPlaybackReading, from frame: Int) {
        stop()
        guard frame >= 0, frame < source.sampleCount else { return }
        self.source = source
        startFrame = frame
        nextFrame = frame
        fill()
    }

    /// Cancel the reader and release both players before writing to any PCM memory they could still use.
    func stop() {
        generation += 1
        refill?.cancel()
        output.stop()
        for pair in pending.values { pair.wipe() }
        pending.removeAll()
        readingMe?.zero()
        readingMe = nil
        source = nil
        started = false
    }

    private func fill() {
        guard let source, refill == nil, pending.count < Self.queueLimit, nextFrame < source.sampleCount else { return }
        let run = generation
        refill = Task { [weak self] in
            await self?.refillLoop(source, run: run)
        }
    }

    private func refillLoop(_ source: any MeetingPlaybackReading, run: Int) async {
        defer {
            refill = nil
            fill()
        }
        do {
            while run == generation, pending.count < Self.queueLimit, nextFrame < source.sampleCount {
                let frame = nextFrame
                let count = min(MeetingPlaybackAudio.chunkSamples, source.sampleCount - frame)
                let me = try await source.read(track: .me, at: frame, count: count)
                guard run == generation, !Task.isCancelled else {
                    me.zero()
                    return
                }
                readingMe = me
                let others = try await source.read(track: .others, at: frame, count: count)
                guard run == generation, !Task.isCancelled else {
                    me.zero()
                    others.zero()
                    return
                }
                readingMe = nil
                // Own the memory before handing buffers to the graph, including failure paths.
                pending[frame] = Pair(me: me, others: others)
                guard me.count == count, others.count == count,
                    let first = DecryptedAudio(samples: me).buffer(from: 0),
                    let second = DecryptedAudio(samples: others).buffer(from: 0)
                else { throw MeetingPlaybackError.invalidBuffer }
                try output.schedule(me: first, others: second) { [weak self] track in
                    self?.finished(track, frame: frame, run: run)
                }
                nextFrame += count
                if !started, pending.count >= 2 || nextFrame == source.sampleCount {
                    try output.start()
                    started = true
                }
            }
        } catch {
            guard run == generation else { return }
            stop()
            onFailure?()
        }
    }

    private func finished(_ track: MeetingTrack, frame: Int, run: Int) {
        guard run == generation, var pair = pending[frame] else { return }
        pair.released.insert(track)
        guard pair.released.count == MeetingTrack.allCases.count else {
            pending[frame] = pair
            return
        }
        pending.removeValue(forKey: frame)
        pair.wipe()
        if let source, nextFrame == source.sampleCount, pending.isEmpty {
            stop()
            onEnd?()
        } else {
            fill()
        }
    }
}
