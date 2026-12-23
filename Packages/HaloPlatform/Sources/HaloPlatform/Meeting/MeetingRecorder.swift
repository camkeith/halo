import Foundation
import HaloCore
import Observation
import Synchronization

/// Where a meeting recorder's whole seconds go (add-meeting-capture D6): the store's meeting journal in the app,
/// a collecting fake in tests. Calls for one track arrive in order.
public protocol MeetingTrackSink: Sendable {
    /// Opens the track's journal; `index` is the timeline sample (a whole second) its first sample lands on.
    func begin(_ track: MeetingTrack, at index: Int) async throws
    /// Appends one or more whole seconds of the track.
    func append(_ samples: [Float], to track: MeetingTrack) async throws
    /// Seals and closes the track's journal.
    func finish(_ track: MeetingTrack) async throws
}

/// Live captions for a recording meeting (add-meeting-capture D7, D9): one `appendAudioForUpdate` per second per
/// track in the app. `index` is the recorder timeline sample of the first sample, so the app can place the update's
/// session-timeline segments. Nil when the track has no live session (no engine for the language, or the service
/// failed).
public protocol MeetingCaptioner: Sendable {
    func update(_ track: MeetingTrack, samples: [Float], at index: Int) async -> LiveTranscriptUpdate?
}

/// What a recorder reports to the meeting's owner.
public enum MeetingRecorderEvent: Sendable, Equatable {
    /// A caption update for a track, in the order its seconds were appended.
    case captions(MeetingTrack, LiveTranscriptUpdate)
    /// A span of zeros on a track (samples on the recorder's timeline).
    case gap(MeetingGap)
    /// The Others track holds silence over these samples although the call may have spoken (add-notch-meetings D13):
    /// its tap missed audio, was being started, or was lost. `gap` leaves out the seconds that were already saved as
    /// silence before the audio came back; this holds them.
    case othersMissing(Range<Int>)
    /// The Others source stopped for good (a second stall, or it could not start); the Me track keeps recording.
    case othersUnavailable
    /// The zeros rule fired and the self-probe read only zeros (D3): Meeting audio is not granted.
    case othersSilent
    /// The track's journal could not open or take a second (D6): its audio is no longer saved. Reported once per
    /// track; the owner stops the meeting.
    case journalFailed(MeetingTrack)
}

/// Records one meeting (add-meeting-capture D2 to D4): the Me track from a `MeetingMicSource`, the Others track from
/// a `SystemAudioSource` (none in person, or until Meeting audio is allowed), both placed on one `TrackTimeline` and
/// never mixed. Each whole second goes to the sink per track (the encrypted journal) and to the captioner (live
/// captions) through two ordered loops per track, so seconds never reorder and a slow caption call never delays the
/// journal.
///
/// A dictation inside the meeting zeroes the Me track from its `keyDown` instant (uptime nanoseconds, converted to
/// host ticks through the injected timebase) to its `settled` signal and reports a `dictation` gap; the Others track
/// keeps recording. Pause stops both inputs and reports a `paused` gap per recorded track at resume. An Others track
/// that starts late (Meeting audio allowed mid-meeting, In person turned off) begins its journal at that second with
/// an `othersUnavailable` gap before it. The owner drives time with `process(through:)` about once a second.
@MainActor @Observable public final class MeetingRecorder {
    public struct Dependencies: Sendable {
        public var mic: any MeetingMicSource
        public var sink: any MeetingTrackSink
        public var captioner: any MeetingCaptioner
        public var probe: any TapProbeRunner
        public var timebase: MachTimebase
        /// Mach host time now.
        public var now: @Sendable () -> UInt64
        /// A call candidate (a non-Halo process) is running output: the zeros rule's condition (D3).
        public var candidateRunsOutput: @MainActor @Sendable () -> Bool

        public init(
            mic: any MeetingMicSource, sink: any MeetingTrackSink, captioner: any MeetingCaptioner,
            probe: any TapProbeRunner, timebase: MachTimebase, now: @escaping @Sendable () -> UInt64,
            candidateRunsOutput: @escaping @MainActor @Sendable () -> Bool
        ) {
            self.mic = mic
            self.sink = sink
            self.captioner = captioner
            self.probe = probe
            self.timebase = timebase
            self.now = now
            self.candidateRunsOutput = candidateRunsOutput
        }
    }

    /// One track's two ordered loops: the journal and the live captions take the same seconds independently, so a
    /// slow caption call never holds a second back from the journal (D6).
    private struct Writer {
        let start: Int
        let journal: AsyncStream<(samples: [Float], index: Int)>.Continuation
        let journalTask: Task<Void, Never>
        let captions: AsyncStream<(samples: [Float], index: Int)>.Continuation
        let captionTask: Task<Void, Never>

        func yield(_ samples: [Float], at index: Int) {
            journal.yield((samples, index))
            captions.yield((samples, index))
        }
    }

    /// How long `stop()` waits for the last caption updates after the journals are finished.
    static let captionDrainLimit = Duration.seconds(5)

    private struct Mute {
        var start: Int
        var end: Int?
    }

    /// Each input stream keeps its own cutoff after a new stream replaces it.
    private final class Input {
        var cutoff: Int?
        var gapReason: MeetingGapReason?
        /// Where the tap was started or rebuilt, until its next audio.
        var startedAt: Int?
    }

    /// What a stalled tap can have lost before its rebuild is reported: the watchdog's 3 s, its check once a second and
    /// the rebuild.
    private static let stallSamples = Int(TapWatchdog.stallSeconds + 2) * TrackTimeline.sampleRate
    /// A started tap delivers its first audio within this. One that stays silent for longer is idle: nothing plays.
    private static let startSamples = 2 * TrackTimeline.sampleRate

    /// Smoothed dBFS per track for the bar (the dictation meter's smoothing).
    public private(set) var levels: [MeetingTrack: Double] = [
        .me: MicrophoneCapture.floor, .others: MicrophoneCapture.floor,
    ]
    /// The louder track's smoothed level.
    public var level: Double { max(levels[.me] ?? MicrophoneCapture.floor, levels[.others] ?? MicrophoneCapture.floor) }
    @ObservationIgnored public var onEvent: (@MainActor (MeetingRecorderEvent) -> Void)?

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private(set) var timeline: TrackTimeline
    @ObservationIgnored private var system: (any SystemAudioSource)?
    @ObservationIgnored private var systemRunning = false
    @ObservationIgnored private var micTask: Task<Void, Never>?
    @ObservationIgnored private var micInput: Input?
    @ObservationIgnored private var systemInput: Input?
    @ObservationIgnored private var systemTask: Task<Void, Never>?
    @ObservationIgnored private var systemEventTask: Task<Void, Never>?
    @ObservationIgnored private var resumePlacement: Task<Void, Never>?
    @ObservationIgnored private var pendingResumes = 0
    @ObservationIgnored private var writers: [MeetingTrack: Writer] = [:]
    /// Timeline index from which the Others track is not captured; nil while it is.
    @ObservationIgnored private var othersMissingSince: Int? = 0
    /// One past the last sample the Others source delivered.
    @ObservationIgnored private var othersHeard = 0
    @ObservationIgnored private var pausedAt: Int?
    @ObservationIgnored private var mutes: [Mute] = []
    @ObservationIgnored private var activeDictations: Set<UUID> = []
    @ObservationIgnored private var zeros = ZerosSignal()
    @ObservationIgnored private var meSpeech = false
    @ObservationIgnored private var started = false
    /// An Others source given while paused: it starts at `resume()`, never while the microphone is stopped.
    @ObservationIgnored private var othersAtResume = false
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var stopped = false
    /// Set after `stop()`'s caption wait: a caption update still in flight is dropped.
    @ObservationIgnored private var captionsClosed = false

    /// A recorder for one meeting; `system` is nil in person and until Meeting audio is allowed.
    public init(_ dependencies: Dependencies, system: (any SystemAudioSource)?) {
        self.dependencies = dependencies
        self.system = system
        timeline = TrackTimeline(startHostTime: dependencies.now(), timebase: dependencies.timebase)
    }

    /// True while the Others source delivers into the meeting.
    public var othersRecording: Bool { systemRunning && othersMissingSince == nil }

    /// True between `pause()` and `resume()`.
    public var isPaused: Bool { pausedAt != nil }

    /// Chunks whose overlap with the track's position was clock skew rather than jitter (D4).
    public var skewCount: Int { timeline.skewCount }

    /// Milliseconds written to the journal so far (both tracks have this length).
    public var recordedMilliseconds: Int { timeline.takenThrough / 16 }

    /// Current host time on the recording timeline, including audio not drained to the journal yet.
    public var timelineMilliseconds: Int { max(0, timeline.index(at: dependencies.now())) / 16 }

    /// Starts the Me track at once and the Others track when a source was given. Throws only when the microphone
    /// cannot start; an Others source that cannot start is reported as `othersUnavailable`.
    /// Dictations already in progress mute Me from sample zero.
    public func start(mutingDictations sessions: Set<UUID> = []) throws {
        guard !started else { return }
        try dependencies.mic.startInput()
        started = true
        timeline = TrackTimeline(startHostTime: dependencies.now(), timebase: dependencies.timebase)
        activeDictations = sessions
        if !sessions.isEmpty { mutes.append(Mute(start: 0)) }
        writers[.me] = makeWriter(.me, at: 0)
        consumeMic()
        if let system { startSystem(system) }
    }

    /// Takes every whole second up to `hostTime` (never past a pause) and hands it to the sink and the captioner.
    public func process(through hostTime: UInt64) {
        guard started, !stopping, resumePlacement == nil else { return }
        take(through: timeline.index(at: hostTime))
    }

    /// Stops both inputs; the paused time becomes a `paused` gap at `resume()`.
    public func pause() {
        guard started, !stopping, pausedAt == nil else { return }
        let cutoff = max(0, timeline.index(at: dependencies.now()))
        pausedAt = cutoff
        micInput?.cutoff = cutoff
        for track in MeetingTrack.allCases { timeline.trimPending(track, at: cutoff) }
        dependencies.mic.stopInput()
        retireSystem(at: cutoff)
    }

    /// Starts both inputs again. Throws when the microphone cannot start (the recorder stays paused).
    public func resume() throws {
        guard let pausedAt, !stopping else { return }
        try dependencies.mic.startInput()
        // A source queued during Pause starts below with its own journal placement.
        let restart = systemRunning && !othersAtResume
        let recording = restart ? system.flatMap { openSystem($0, missingFrom: pausedAt) } : nil
        let index = max(pausedAt, timeline.index(at: dependencies.now()))
        self.pausedAt = nil
        let placement = placePause(from: pausedAt, to: index, includesOthers: journals(.others))
        consumeMic(after: placement)
        if let recording { consumeSystem(recording, after: placement) }
        if othersAtResume, let system {
            othersAtResume = false
            let journalStart = pausedAt / TrackTimeline.sampleRate * TrackTimeline.sampleRate
            startSystem(system, journalStart: journalStart)
        }
    }

    /// Starts the Others track from `source` now (Meeting audio allowed, or In person turned off), or at `resume()`
    /// while paused. The first start opens its journal at that second, with an `othersUnavailable` gap before it.
    public func startOthers(_ source: any SystemAudioSource) {
        guard started, !stopping, !othersRecording else { return }
        system = source
        guard pausedAt == nil else {
            othersAtResume = true
            return
        }
        startSystem(source)
    }

    /// Stops the Others track (In person turned on); it holds zeros from here, reported as `othersUnavailable`.
    public func stopOthers() {
        guard !stopping else { return }
        othersAtResume = false
        guard systemRunning else { return }
        let cutoff = max(0, timeline.index(at: dependencies.now()))
        retireSystem(at: cutoff)
        systemRunning = false
        loseOthers(at: cutoff, report: false)
    }

    /// Mutes the Me track for a dictation inside the meeting (D2).
    public func dictation(_ signal: DictationSignal) {
        guard started, !stopping else { return }
        switch signal {
        case .keyDown(let id, let uptimeNanoseconds):
            guard activeDictations.insert(id).inserted, activeDictations.count == 1 else { return }
            let index = max(0, timeline.index(at: ticks(uptimeNanoseconds: uptimeNanoseconds)))
            mutes.append(Mute(start: index))
        case .settled(let id, _, _, _, _):
            guard activeDictations.remove(id) != nil, activeDictations.isEmpty else { return }
            closeDictation(at: timeline.index(at: dependencies.now()))
        }
    }

    /// Stops both inputs, writes the last second (padded to a whole second), reports the open spans and finishes
    /// both journals. Returns when every write has finished.
    public func stop() async {
        guard started, !stopping else { return }
        stopping = true
        let now = pausedAt ?? max(0, timeline.index(at: dependencies.now()))
        let end = (now + TrackTimeline.sampleRate - 1) / TrackTimeline.sampleRate * TrackTimeline.sampleRate
        micInput?.cutoff = now
        dependencies.mic.stopInput()
        retireSystem(at: now)
        closeDictation(at: now)
        if pausedAt != nil || resumePlacement != nil { await micTask?.value }
        await systemTask?.value
        if writers[.others] != nil, let since = othersMissingSince, now > since {
            onEvent?(.gap(MeetingGap(track: .others, start: since, end: now, reason: .othersUnavailable)))
        }
        if let pausedAt {
            take(through: pausedAt)
            for gap in timeline.padAll(to: end, reason: .paused) where journals(gap.track) { onEvent?(.gap(gap)) }
            self.pausedAt = nil
        }
        take(through: end)
        stopped = true
        micTask?.cancel()
        let open = Array(writers.values)
        for writer in open {
            writer.journal.finish()
            writer.captions.finish()
        }
        // The journals first: every second is sealed whatever the speech service does.
        for writer in open { await writer.journalTask.value }
        // Then the captions, for at most `captionDrainLimit`: a hung service never holds the stop.
        let captionTasks = open.map(\.captionTask)
        _ = await withDeadline(Self.captionDrainLimit) {
            for task in captionTasks { await task.value }
        }
        for task in captionTasks { task.cancel() }
        captionsClosed = true
    }

    // MARK: Placement

    private func consumeMic(after placement: Task<Void, Never>? = nil) {
        let input = Input()
        micInput = input
        let chunks = dependencies.mic.timedChunks()
        micTask = Task { [weak self] in
            await placement?.value
            for await chunk in chunks {
                guard let self else { return }
                self.place(chunk, on: .me, from: input)
            }
        }
    }

    private func placePause(from start: Int, to end: Int, includesOthers: Bool) -> Task<Void, Never> {
        let previousMic = micTask
        let previousSystem = systemTask
        pendingResumes += 1
        let placement = Task { [weak self] in
            // The stopped inputs finish their streams synchronously. Keep their valid prefixes before padding.
            await previousMic?.value
            await previousSystem?.value
            guard let self else { return }
            self.take(through: start)
            for gap in self.timeline.padAll(to: end, reason: .paused) where gap.track == .me || includesOthers {
                self.onEvent?(.gap(gap))
            }
            self.pendingResumes -= 1
            if self.pendingResumes == 0 { self.resumePlacement = nil }
        }
        resumePlacement = placement
        return placement
    }

    private func startSystem(_ source: any SystemAudioSource, journalStart: Int? = nil) {
        guard let recording = openSystem(source, journalStart: journalStart) else { return }
        consumeSystem(recording, after: resumePlacement)
    }

    private func openSystem(
        _ source: any SystemAudioSource, journalStart: Int? = nil, missingFrom: Int = 0
    ) -> SystemAudioRecording? {
        let recording: SystemAudioRecording
        do {
            recording = try source.start()
        } catch {
            loseOthers(at: othersMissingSince ?? missingFrom, report: true)
            return nil
        }
        systemRunning = true
        let index = max(0, timeline.index(at: dependencies.now()))
        if writers[.others] == nil {
            writers[.others] = makeWriter(.others, at: max(timeline.takenThrough, journalStart ?? 0))
        }
        if let since = othersMissingSince, index - since > TrackTimeline.tolerance {
            onEvent?(.gap(MeetingGap(track: .others, start: since, end: index, reason: .othersUnavailable)))
            reportMissing(from: since, to: index)
        }
        othersMissingSince = nil
        return recording
    }

    private func consumeSystem(_ recording: SystemAudioRecording, after placement: Task<Void, Never>?) {
        let previous = systemTask
        let input = Input()
        input.startedAt = max(0, timeline.index(at: dependencies.now()))
        systemInput = input
        systemTask = Task { [weak self] in
            await previous?.value
            await placement?.value
            for await chunk in recording.chunks {
                guard let self else { return }
                self.place(chunk, on: .others, from: input)
            }
        }
        systemEventTask = Task { [weak self] in
            for await event in recording.events {
                guard let self, self.systemInput === input else { return }
                self.handle(event, from: input)
            }
        }
    }

    private func retireSystem(at cutoff: Int) {
        guard let systemInput else { return }
        systemInput.cutoff = cutoff
        self.systemInput = nil
        systemEventTask?.cancel()
        systemEventTask = nil
        system?.stop()
    }

    private func handle(_ event: SystemAudioEvent, from input: Input) {
        switch event {
        case .rebuilt(let reason):
            input.gapReason = reason == .stalled ? .stall : .rebuild
            let now = max(0, timeline.index(at: dependencies.now()))
            reportMissing(from: max(othersHeard, now - Self.stallSamples), to: now)
            input.startedAt = now
        case .unavailable:
            let cutoff = max(0, timeline.index(at: dependencies.now()))
            reportMissing(from: max(othersHeard, cutoff - Self.stallSamples), to: cutoff)
            retireSystem(at: cutoff)
            systemRunning = false
            loseOthers(at: cutoff, report: true)
        }
    }

    private func loseOthers(at index: Int, report: Bool) {
        if othersMissingSince == nil { othersMissingSince = index }
        if report { onEvent?(.othersUnavailable) }
    }

    private func place(_ received: TimedChunk, on track: MeetingTrack, from input: Input) {
        guard !stopped else { return }
        var chunk = received
        if let cutoff = input.cutoff {
            let keep = cutoff - timeline.index(at: chunk.hostTime)
            guard keep > 0 else { return }
            if keep < chunk.samples.count { chunk.samples.removeLast(chunk.samples.count - keep) }
        }
        var reason: MeetingGapReason?
        if chunk.discontinuity {
            reason = input.gapReason ?? .rebuild
        }
        input.gapReason = nil
        if track == .others { noteHeard(chunk, from: input) }
        if let gap = timeline.place(chunk, on: track, reason: reason) { onEvent?(.gap(gap)) }
        let seconds = Double(chunk.samples.count) / Double(TrackTimeline.sampleRate)
        let target = MicrophoneCapture.dBFS(rms: MicrophoneCapture.rms(chunk.samples))
        levels[track] = MicrophoneCapture.smooth(
            previous: levels[track] ?? MicrophoneCapture.floor, target: target, dt: seconds)
    }

    /// Reports what the Others track missed before `chunk`: since the tap started, or since its last audio when that is
    /// not saved yet. Older silence is a tap that was idle, because nothing played. Also reports the part of `chunk`
    /// whose seconds were already saved as silence, because it comes too late.
    private func noteHeard(_ chunk: TimedChunk, from input: Input) {
        let start = timeline.index(at: chunk.hostTime)
        let end = start + chunk.samples.count
        let position = timeline.position(of: .others)
        var missingFrom = position
        if let startedAt = input.startedAt, start - startedAt <= Self.startSamples {
            missingFrom = max(othersHeard, min(position, startedAt))
        }
        input.startedAt = nil
        reportMissing(from: missingFrom, to: start)
        reportMissing(from: max(start, othersHeard), to: min(end, position))
        othersHeard = max(othersHeard, end)
    }

    /// Shorter breaks are the tap following the audio clock, not lost audio.
    private func reportMissing(from start: Int, to end: Int) {
        let shortest = Int(SystemAudioTap.gapSeconds * Double(TrackTimeline.sampleRate))
        if end - start > shortest { onEvent?(.othersMissing(start..<end)) }
    }

    // MARK: Seconds

    private func take(through requested: Int) {
        let index = pausedAt.map { min($0, requested) } ?? requested
        let start = timeline.takenThrough
        let taken = timeline.take(through: index)
        guard var me = taken[.me], !me.isEmpty else { return }
        applyMutes(to: &me, from: start)
        writers[.me]?.yield(me, at: start)
        guard let othersWriter = writers[.others], var others = taken[.others] else { return }
        // A tap granted during Pause can start while Me still drains the pre-pause tail.
        let othersStart = max(start, othersWriter.start)
        let skip = othersStart - start
        guard skip < others.count else { return }
        if skip > 0 { others.removeFirst(skip) }
        othersWriter.yield(others, at: othersStart)
        guard othersRecording else { return }
        var offset = 0
        while offset < others.count {
            let second = others[offset..<min(others.count, offset + TrackTimeline.sampleRate)]
            offset += TrackTimeline.sampleRate
            let fired = zeros.observe(
                duration: Double(second.count) / Double(TrackTimeline.sampleRate),
                allZero: !second.contains { $0 != 0 }, candidateRunsOutput: dependencies.candidateRunsOutput(),
                meSpeech: meSpeech)
            meSpeech = false
            if fired { runProbe() }
        }
    }

    private func applyMutes(to samples: inout [Float], from start: Int) {
        let end = start + samples.count
        for mute in mutes {
            let lower = max(start, mute.start)
            let upper = min(end, mute.end ?? end)
            guard lower < upper else { continue }
            for index in lower..<upper { samples[index - start] = 0 }
        }
        // Mutes that ended before this second are done.
        mutes.removeAll { mute in mute.end.map { $0 <= end } ?? false }
    }

    private func closeDictation(at index: Int) {
        guard let last = mutes.indices.last, mutes[last].end == nil else { return }
        let start = mutes[last].start
        let end = max(start, index)
        mutes[last].end = end
        onEvent?(.gap(MeetingGap(track: .me, start: start, end: end, reason: .dictation)))
    }

    private func runProbe() {
        let probe = dependencies.probe
        Task { [weak self] in
            guard let reading = try? await probe.run(), reading.verdict == .notGranted else { return }
            self?.onEvent?(.othersSilent)
        }
    }

    private func journals(_ track: MeetingTrack) -> Bool {
        track == .me || (writers[.others] != nil && othersMissingSince == nil)
    }

    private func makeWriter(_ track: MeetingTrack, at index: Int) -> Writer {
        let (journalStream, journal) = AsyncStream.makeStream(of: (samples: [Float], index: Int).self)
        let (captionStream, captions) = AsyncStream.makeStream(of: (samples: [Float], index: Int).self)
        let sink = dependencies.sink
        let captioner = dependencies.captioner
        let journalTask = Task { [weak self] in
            let began = (try? await sink.begin(track, at: index)) != nil
            var journaling = began
            if !began { self?.onEvent?(.journalFailed(track)) }
            for await (samples, _) in journalStream where journaling {
                do {
                    try await sink.append(samples, to: track)
                } catch {
                    journaling = false
                    self?.onEvent?(.journalFailed(track))
                }
            }
            // A journal that opened is always finished, after a failed write too: the store keeps the complete
            // frames written before the failure (add-meeting-capture D6) and wipes the journal's key now, instead of
            // leaving the track for the next open to salvage after the final pass already ran without it.
            if began { try? await sink.finish(track) }
        }
        let captionTask = Task { [weak self] in
            for await (samples, start) in captionStream {
                guard !Task.isCancelled else { return }
                if let update = await captioner.update(track, samples: samples, at: start) {
                    self?.received(update, on: track)
                }
            }
        }
        return Writer(
            start: index, journal: journal, journalTask: journalTask, captions: captions, captionTask: captionTask)
    }

    private func received(_ update: LiveTranscriptUpdate, on track: MeetingTrack) {
        guard !captionsClosed else { return }
        if track == .me, update.speech.contains(true) { meSpeech = true }
        onEvent?(.captions(track, update))
    }

    /// Uptime nanoseconds (`DispatchTime`) as mach host ticks through the injected timebase (D2).
    private func ticks(uptimeNanoseconds: UInt64) -> UInt64 {
        let numer = UInt64(max(dependencies.timebase.numer, 1))
        let denom = UInt64(max(dependencies.timebase.denom, 1))
        return uptimeNanoseconds / numer * denom + uptimeNanoseconds % numer * denom / numer
    }
}

/// `operation`'s result, or nil when it does not finish within `limit` (add-meeting-capture D6: a hung speech
/// service never holds a meeting's stop). Past the limit the operation keeps running and nothing waits for it.
public func withDeadline<T: Sendable>(_ limit: Duration, _ operation: @escaping @Sendable () async -> T) async -> T? {
    let first = FirstResult<T>()
    return await withCheckedContinuation { continuation in
        first.set(continuation)
        let timer = Task {
            try? await Task.sleep(for: limit)
            first.resume(nil)
        }
        Task {
            first.resume(await operation())
            timer.cancel()
        }
    }
}

/// Resumes one continuation with whichever answer comes first.
private final class FirstResult<T: Sendable>: Sendable {
    private let continuation = Mutex<CheckedContinuation<T?, Never>?>(nil)

    func set(_ continuation: CheckedContinuation<T?, Never>) {
        self.continuation.withLock { $0 = continuation }
    }

    func resume(_ value: T?) {
        continuation.withLock { $0.take() }?.resume(returning: value)
    }
}
