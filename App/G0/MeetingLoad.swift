#if DEBUG
    import Darwin
    import Foundation
    import HaloCore
    import HaloPlatform
    import Synchronization

    /// `G0_LOAD=meeting` (add-meeting-capture D20): a meeting through the real `MeetingRecorder` whose Me and Others
    /// tracks loop g0's fixture at real time, with live captions through the real `HaloSpeech.xpc`. The first trial
    /// starts the meeting; later trials resume it and the idle trials pause it, so its live windows keep decoding
    /// across the run (a window needs 13 s of audio, longer than one trial). g0 never opens the owner's library, so
    /// the recorder's seconds go to a sink that drops them. `steps()` is each live window's decode time since the
    /// last `start()`.
    final class MeetingLoad: G0Load {
        let name = "meeting"
        private let speech: any MeetingSpeech
        private let fixture: [Float]
        private let timebase = MachTimebase.live
        private var recorder: MeetingRecorder?
        private var timer: WindowTimer?
        private var ticker: Task<Void, Never>?
        private var lastSteps: [Double] = []

        init(speech: any MeetingSpeech, fixture: [Float]) {
            self.speech = speech
            self.fixture = fixture
        }

        func start() async {
            timer?.reset()
            if let recorder {
                try? recorder.resume()
            } else {
                let timer = WindowTimer(LiveCaptions(speech: speech, language: .en))
                let recorder = MeetingRecorder(
                    MeetingRecorder.Dependencies(
                        mic: LoopingFixtureMic(samples: fixture, timebase: timebase), sink: DroppingSink(),
                        captioner: timer, probe: HeardProbe(), timebase: timebase, now: { mach_absolute_time() },
                        candidateRunsOutput: { false }),
                    system: LoopingFixtureOthers(samples: fixture, timebase: timebase))
                guard (try? recorder.start()) != nil else { return }
                self.recorder = recorder
                self.timer = timer
            }
            startTicking()
        }

        func stop() async {
            ticker?.cancel()
            ticker = nil
            recorder?.pause()
            lastSteps = timer?.steps() ?? []
        }

        func steps() -> [Double] { lastSteps }

        /// Ends the meeting and its live sessions (tests; a g0 run ends with the process).
        func finish() async {
            ticker?.cancel()
            ticker = nil
            await recorder?.stop()
            await timer?.finish()
            recorder = nil
            timer = nil
        }

        /// The coordinator's cadence: whole seconds up to half a second ago, once a second.
        private func startTicking() {
            let lag = UInt64(5e8 * Double(max(timebase.denom, 1)) / Double(max(timebase.numer, 1)))
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let recorder = self?.recorder else { return }
                    recorder.process(through: mach_absolute_time() &- lag)
                }
            }
        }
    }

    /// Times live caption updates and keeps one step per decoded window: the service decodes a 15 s window each
    /// time a session has 11 s of new center audio plus 2 s of right context (13 s for the first, D8), so the update
    /// whose samples cross that mark carries the window's decode. An update that crosses several marks (the zeros of
    /// a resume) splits its time between them.
    nonisolated final class WindowTimer: MeetingCaptioner {
        static let firstWindow = 13 * SpeechAudioFormat.sampleRate
        static let hop = 11 * SpeechAudioFormat.sampleRate

        private struct State {
            var fed: [MeetingTrack: Int] = [:]
            var steps: [Double] = []
        }

        private let inner: any MeetingCaptioner
        private let state = Mutex(State())

        init(_ inner: any MeetingCaptioner) {
            self.inner = inner
        }

        func update(_ track: MeetingTrack, samples: [Float], at index: Int) async -> LiveTranscriptUpdate? {
            let start = ContinuousClock.now
            let update = await inner.update(track, samples: samples, at: index)
            let milliseconds = SpinShared.milliseconds(start.duration(to: .now))
            state.withLock { state in
                let before = state.fed[track, default: 0]
                let after = before + samples.count
                state.fed[track] = after
                let windows = Self.windows(after) - Self.windows(before)
                if windows > 0 {
                    state.steps += repeatElement(milliseconds / Double(windows), count: windows)
                }
            }
            return update
        }

        /// Windows a session has decoded after `samples` of audio.
        static func windows(_ samples: Int) -> Int {
            samples < firstWindow ? 0 : (samples - firstWindow) / hop + 1
        }

        func steps() -> [Double] { state.withLock { $0.steps } }

        func reset() { state.withLock { $0.steps = [] } }

        func finish() async {
            if let captions = inner as? LiveCaptions { _ = await captions.finishAll() }
        }
    }

    /// Plays `samples` on a loop at real time in 100 ms chunks, each stamped with the host time of its first sample
    /// and yielded after the 100 ms it covers.
    nonisolated func playLoop(
        _ samples: [Float], timebase: MachTimebase, into continuation: AsyncStream<TimedChunk>.Continuation
    ) -> Task<Void, Never> {
        Task.detached {
            let size = SpeechAudioFormat.sampleRate / 10
            let source = samples.isEmpty ? [Float](repeating: 0, count: size) : samples
            let begin = mach_absolute_time()
            let clock = ContinuousClock()
            let start = clock.now
            var index = 0
            while !Task.isCancelled {
                try? await clock.sleep(until: start + .milliseconds(100 * (index + 1)))
                guard !Task.isCancelled else { return }
                let offset = index * size
                let chunk = (0..<size).map { source[(offset + $0) % source.count] }
                let nanoseconds = UInt64(index) * 100_000_000
                let ticks = nanoseconds * UInt64(max(timebase.denom, 1)) / UInt64(max(timebase.numer, 1))
                continuation.yield(TimedChunk(samples: chunk, hostTime: begin + ticks))
                index += 1
            }
        }
    }

    /// The Me track: g0's fixture on a loop; the real microphone is never opened.
    nonisolated final class LoopingFixtureMic: MeetingMicSource {
        private let samples: [Float]
        private let timebase: MachTimebase
        private let playing = Mutex<(task: Task<Void, Never>, input: AsyncStream<TimedChunk>.Continuation)?>(nil)

        init(samples: [Float], timebase: MachTimebase) {
            self.samples = samples
            self.timebase = timebase
        }

        @MainActor func startInput() throws {}

        @MainActor func stopInput() {
            let old = playing.withLock { playing in
                defer { playing = nil }
                return playing
            }
            old?.task.cancel()
            old?.input.finish()
        }

        func timedChunks() -> AsyncStream<TimedChunk> {
            let (stream, input) = AsyncStream.makeStream(of: TimedChunk.self)
            let task = playLoop(samples, timebase: timebase, into: input)
            let old = playing.withLock { playing in
                defer { playing = (task, input) }
                return playing
            }
            old?.task.cancel()
            old?.input.finish()
            return stream
        }
    }

    /// The Others track: g0's fixture on a loop, a Debug-only stand-in for the process tap.
    nonisolated final class LoopingFixtureOthers: SystemAudioSource {
        let chunks: AsyncStream<TimedChunk>
        let events: AsyncStream<SystemAudioEvent>
        private let input: AsyncStream<TimedChunk>.Continuation
        private let eventInput: AsyncStream<SystemAudioEvent>.Continuation
        private let samples: [Float]
        private let timebase: MachTimebase
        private let task = Mutex<Task<Void, Never>?>(nil)

        init(samples: [Float], timebase: MachTimebase) {
            self.samples = samples
            self.timebase = timebase
            (chunks, input) = AsyncStream.makeStream(of: TimedChunk.self)
            (events, eventInput) = AsyncStream.makeStream(of: SystemAudioEvent.self)
        }

        deinit {
            task.withLock { $0?.cancel() }
            input.finish()
            eventInput.finish()
        }

        func start() throws {
            let next = playLoop(samples, timebase: timebase, into: input)
            task.withLock { task in
                task?.cancel()
                task = next
            }
        }

        func stop() {
            task.withLock { task in
                task?.cancel()
                task = nil
            }
        }
    }

    /// The zeros rule never fires on a fixture, but a probe always reads the tone.
    nonisolated struct HeardProbe: TapProbeRunner {
        func run() async throws -> TapProbeReading { TapProbeReading(samples: [0, 0.2]) }
    }

    /// Drops every second: g0 never writes the owner's library.
    nonisolated struct DroppingSink: MeetingTrackSink {
        func begin(_ track: MeetingTrack, at index: Int) async throws {}
        func append(_ samples: [Float], to track: MeetingTrack) async throws {}
        func finish(_ track: MeetingTrack) async throws {}
    }
#endif
