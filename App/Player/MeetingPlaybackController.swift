import AppKit
import HaloCore
import HaloData
import HaloUI
import Observation

/// Owns replay for the visible meeting page. The store invalidates this owner before removing audio.
@MainActor @Observable final class MeetingPlaybackController {
    private(set) var meetingID: String?
    private(set) var isPlaying = false
    private(set) var isEngaged = false
    private(set) var loading = false
    private(set) var unavailable = false
    private(set) var speed: PlaybackSpeed
    private(set) var refreshRevision = 0
    private(set) var volumeMe: Float = 1
    private(set) var volumeOthers: Float = 1

    @ObservationIgnored private let queue: MeetingPlaybackQueue
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var invalidatePage: (@MainActor () -> Void)?
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var source: MeetingPlaybackAudio?
    @ObservationIgnored private var recordings: [MeetingRecordingInfo] = []
    @ObservationIgnored private var generation: Int?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private let sleepCenter: NotificationCenter
    @ObservationIgnored private var sleepObserver: (any NSObjectProtocol)?
    @ObservationIgnored var canPlay: @MainActor () -> Bool = { true }
    @ObservationIgnored var willPlay: @MainActor () -> Void = {}
    @ObservationIgnored private var speech: [Range<Int>] = []
    private(set) var silences = MeetingSilences()
    private(set) var skipSilences = false
    private var duration = 0.0
    private var position = 0.0
    private var envelopes: [MeetingTrack: WaveformEnvelope] = [:]
    private var version = 0
    private var seeks = 0

    private static let sampleRate = Double(SpeechAudioFormat.sampleRate)

    init(
        queue: MeetingPlaybackQueue = MeetingPlaybackQueue(), defaults: UserDefaults = .standard,
        sleepCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.queue = queue
        self.defaults = defaults
        self.sleepCenter = sleepCenter
        speed = PlaybackSpeed(storedValue: defaults.object(forKey: PlaybackKind.meeting.speedDefaultsKey) as? Double)
        queue.onEnd = { [weak self] in
            self?.isPlaying = false
            self?.isEngaged = false
            self?.position = 0
        }
        queue.onFailure = { [weak self] in
            self?.isPlaying = false
            self?.unavailable = true
        }
        queue.onInterruption = { [weak self] frame in
            if let frame { self?.position = Double(frame) / Self.sampleRate }
            self?.isPlaying = false
            self?.resumeAfterScrub = false
        }
        sleepObserver = sleepCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    isolated deinit {
        if let sleepObserver { sleepCenter.removeObserver(sleepObserver) }
        work?.cancel()
        queue.stop()
    }

    func attach(id: String, owner: UUID, invalidatePage: @escaping @MainActor () -> Void) {
        guard self.owner != owner else { return }
        clear()
        self.owner = owner
        self.invalidatePage = invalidatePage
        suspended = false
        meetingID = id
        speed = PlaybackSpeed(storedValue: defaults.object(forKey: PlaybackKind.meeting.speedDefaultsKey) as? Double)
    }

    func detach(owner: UUID) {
        guard self.owner == owner else { return }
        clear()
        self.owner = nil
        invalidatePage = nil
        meetingID = nil
    }

    func invalidate(_ ids: Set<String>?) {
        guard let meetingID, ids?.contains(meetingID) ?? true else { return }
        clear()
        invalidatePage?()
        refreshRevision += 1
    }

    func suspend() {
        suspended = true
        clear()
    }

    func resumeIfSuspended() {
        guard suspended else { return }
        suspended = false
        if owner != nil { refreshRevision += 1 }
    }

    /// A title or live transcript update does not discard a source whose audio membership is still current.
    func present(_ record: MeetingRecord?, segments: [MeetingSegment] = [], owner: UUID, store: LocalStore) {
        guard self.owner == owner, !suspended else { return }
        guard let record, record.id == meetingID, record.hasAudio, record.trashedAt == nil,
            [.done, .interrupted, .failed].contains(record.state)
        else {
            if generation != nil || unavailable { clear() }
            return
        }
        let framesPerMs = SpeechAudioFormat.sampleRate / 1000
        let spans: [Range<Int>] = segments.compactMap { segment in
            guard segment.endMs > segment.startMs, segment.endMs <= Int.max / framesPerMs,
                segment.endMs > 0
            else { return nil }
            return (max(0, segment.startMs) * framesPerMs)..<(segment.endMs * framesPerMs)
        }
        if generation == record.redactionGeneration, recordings == record.recordings {
            guard speech != spans else { return }
            speech = spans
            if let source {
                let updated = MeetingSilences(speech: spans, sampleCount: source.sampleCount)
                guard updated != silences else { return }
                silences = updated
                if skipSilences {
                    skipSilences = !updated.gaps.isEmpty
                    if isPlaying { seek(to: playbackPosition) }
                }
            }
            return
        }
        clear()
        speech = spans
        generation = record.redactionGeneration
        recordings = record.recordings
        loading = true
        let token = loadToken
        work = Task { [weak self] in
            do {
                let source = try await MeetingPlaybackAudio(record: record, store: store)
                guard let self, loadToken == token, !Task.isCancelled else { return }
                self.source = source
                self.silences = MeetingSilences(speech: self.speech, sampleCount: source.sampleCount)
                self.duration = Double(source.sampleCount) / Self.sampleRate
                self.loading = false
                for track in MeetingTrack.allCases {
                    let envelope = try await source.envelope(for: track)
                    guard loadToken == token, !Task.isCancelled else { return }
                    envelopes[track] = envelope
                    version += 1
                }
            } catch {
                guard let self, loadToken == token, !Task.isCancelled else { return }
                clear()
                unavailable = true
            }
        }
    }

    private func clear() {
        loadToken = UUID()
        work?.cancel()
        work = nil
        queue.stop()
        source = nil
        generation = nil
        recordings = []
        speech = []
        silences = MeetingSilences()
        skipSilences = false
        isPlaying = false
        isEngaged = false
        resumeAfterScrub = false
        loading = false
        unavailable = false
        duration = 0
        position = 0
        envelopes = [:]
        version += 1
    }

    func retry() {
        guard unavailable else { return }
        clear()
        refreshRevision += 1
    }

    var ready: Bool { duration > 0 && !unavailable }

    var state: TranscriptPlayerState? {
        guard let meetingID, loading || ready else { return nil }
        return TranscriptPlayerState(
            id: meetingID, availability: loading ? .loading : .ready, duration: duration, isPlaying: isPlaying,
            isEngaged: isEngaged, speedNotch: speed.notch, speedLabels: PlaybackSpeed.allCases.map { $0.label() },
            speedValues: PlaybackSpeed.allCases.map { $0.accessibilityValue() }, version: version,
            playLabel: "Play meeting", pauseLabel: "Pause meeting", seeks: seeks, meetingTracks: true)
    }

    var actions: TranscriptPlayerActions {
        TranscriptPlayerActions(
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            seek: { [weak self] in self?.seek(to: $0) },
            setSpeedNotch: { [weak self] in self?.setSpeed(PlaybackSpeed(notch: $0)) },
            scrubbing: { [weak self] in self?.scrub($0) })
    }

    func play() {
        guard let source, ready, !isPlaying, canPlay() else { return }
        willPlay()
        if position >= duration { position = 0 }
        queue.rate = Float(speed.rate)
        let frame = min(Int((position * Self.sampleRate).rounded()), source.sampleCount - 1)
        queue.play(source, from: frame, skipping: skipSilences ? silences : MeetingSilences())
        isPlaying = true
        isEngaged = true
    }

    func setSkipSilences(_ enabled: Bool) {
        guard enabled != skipSilences, !silences.gaps.isEmpty else { return }
        skipSilences = enabled
        if isPlaying { seek(to: playbackPosition) }
    }

    func pause() {
        resumeAfterScrub = false
        guard isPlaying else { return }
        position = playbackPosition
        queue.stop()
        isPlaying = false
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to seconds: Double) {
        guard ready, seconds.isFinite else { return }
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        position = min(max(seconds, 0), duration)
        seeks += 1
        if wasPlaying, position < duration { play() }
    }

    func skip(by seconds: Double) { seek(to: playbackPosition + seconds) }

    private func scrub(_ active: Bool) {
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
        queue.rate = Float(speed.rate)
        defaults.set(speed.rate, forKey: PlaybackKind.meeting.speedDefaultsKey)
    }

    func resetSpeed() {
        speed = .normal
        queue.rate = Float(speed.rate)
    }

    func setVolume(_ gain: Float, for track: MeetingTrack) {
        let volume = min(max(gain, 0), 1)
        if track == .me { volumeMe = volume } else { volumeOthers = volume }
        queue.setVolume(volume, for: track)
    }
}

extension MeetingPlaybackController: TranscriptPlaybackSource {
    var playbackPosition: Double { queue.playhead.map { Double($0) / Self.sampleRate } ?? position }

    func waveformLevels(columns: Int) -> [Double] { levels(for: .me, columns: columns) }

    func secondaryWaveformLevels(columns: Int) -> [Double] { levels(for: .others, columns: columns) }

    private func levels(for track: MeetingTrack, columns: Int) -> [Double] {
        guard let envelope = envelopes[track], columns > 0 else { return [] }
        return envelope.columns(width: Double(columns), pointsPerColumn: 1).map { WaveformEnvelope.level($0) }
    }

    func rulerTicks(width: Double) -> [PlayerTick] {
        TimeRuler.ticks(duration: duration, width: width).map {
            PlayerTick(x: $0.x, isMajor: $0.isMajor, label: $0.label)
        }
    }

    func spokenWords(near seconds: Double) -> [String] { [] }
    func readingHighlight(at seconds: Double) -> ReadingHighlight? { nil }
    func wordStart(at location: Int) -> Double? { nil }
    func wordStart(from seconds: Double, forward: Bool) -> Double? { nil }
}
