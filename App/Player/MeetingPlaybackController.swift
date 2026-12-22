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
    /// Lets the page's transcript follow what plays (add-meeting-replay D2).
    @ObservationIgnored let reader = MeetingReplayReader()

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
    /// The segments the page shows, and the language they are in.
    @ObservationIgnored private var shown: [MeetingSegment] = []
    @ObservationIgnored private var language = DictationLanguage.en
    /// The words' times; nil where nothing can make them (fixtures), and then whole lines light.
    @ObservationIgnored private let words: MeetingWordTimes?
    /// Where the words ahead were last asked for.
    @ObservationIgnored private var preparedAt = -Double.infinity
    /// The last word click. Only that one acts once its line has times.
    @ObservationIgnored private var click = 0
    /// How long a click on a word waits for its line's times before the line plays from its start. They can stand
    /// behind a Retry of a long dictation.
    @ObservationIgnored var clickWait = Duration.seconds(1)
    @ObservationIgnored private var isScrubbing = false
    private var armedFromWord = false
    /// The meeting's chapters and its decision and action item ticks, as the page made them (add-meeting-replay D6,
    /// D7, D9). `state` cuts them to the audio that is left.
    private(set) var chapters: [MeetingChapter] = []
    private(set) var marks: [PlayerMark] = []
    /// The chapter that plays, or is paused part way; nil while not engaged. It changes in the main actor turn after a
    /// frame, a seek or new chapters cross a boundary, because frames come inside SwiftUI updates.
    private(set) var currentChapter: MeetingChapter?
    @ObservationIgnored private var chapterPosition = 0.0
    @ObservationIgnored private var chapterPending = false
    private(set) var silences = MeetingSilences()
    private(set) var skipSilences = false
    private var duration = 0.0
    private var position = 0.0
    private var envelopes: [MeetingTrack: WaveformEnvelope] = [:]
    private var version = 0
    private var seeks = 0

    private static let sampleRate = Double(SpeechAudioFormat.sampleRate)

    init(
        queue: MeetingPlaybackQueue = MeetingPlaybackQueue(), words: MeetingWordTimes? = nil,
        defaults: UserDefaults = .standard,
        sleepCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.queue = queue
        self.words = words
        self.defaults = defaults
        self.sleepCenter = sleepCenter
        speed = PlaybackSpeed(storedValue: defaults.object(forKey: PlaybackKind.meeting.speedDefaultsKey) as? Double)
        queue.onEnd = { [weak self] in
            self?.isPlaying = false
            self?.isEngaged = false
            self?.position = 0
            self?.syncReader()
        }
        queue.onFailure = { [weak self] in
            self?.isPlaying = false
            self?.unavailable = true
            self?.syncReader()
        }
        queue.onInterruption = { [weak self] frame in
            if let frame { self?.position = Double(frame) / Self.sampleRate }
            self?.isPlaying = false
            self?.resumeAfterScrub = false
            self?.syncReader()
        }
        reader.toggle = { [weak self] in self?.toggle() }
        reader.play = { [weak self] id, location, plays in self?.play(line: id, at: location, plays: plays) }
        reader.highlight = { [weak self] id, seconds in self?.words?.highlight(id: id, at: seconds) }
        words?.onReady = { [weak self] _ in
            guard let self else { return }
            reader.advance(to: playbackPosition)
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

    /// A title or live transcript update does not discard a source whose audio membership is still current. `shown` is
    /// the segments the page shows, the only ones playback follows.
    func present(
        _ record: MeetingRecord?, segments: [MeetingSegment] = [], shown: Set<String> = [], owner: UUID,
        store: LocalStore
    ) {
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
        let shown = segments.filter { shown.contains($0.id) }
        let language = record.language.flatMap(DictationLanguage.init(rawValue:)) ?? .en
        if generation == record.redactionGeneration, recordings == record.recordings {
            self.shown = shown
            self.language = language
            giveLines()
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
        self.shown = shown
        self.language = language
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
                self.giveLines()
                self.syncReader()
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
        isScrubbing = false
        loading = false
        unavailable = false
        duration = 0
        position = 0
        envelopes = [:]
        version += 1
        shown = []
        chapters = []
        marks = []
        click += 1
        armedFromWord = false
        giveLines()
        syncReader()
    }

    /// Nothing plays from a line that starts where the audio that is left has ended, so the reader does not get it.
    private func giveLines() {
        let playable = shown.filter { Double($0.startMs) < duration * 1_000 }
        reader.setLines(
            playable.map { .init(id: $0.id, startMilliseconds: $0.startMs, endMilliseconds: $0.endMs) })
        words?.use(source, segments: playable, language: language)
    }

    /// Tells the reader what plays, after every change of it.
    private func syncReader() {
        reader.update(
            isAvailable: ready, isEngaged: isEngaged, isPlaying: isPlaying, rate: speed.rate, seeks: seeks)
        noteChapter(at: playbackPosition)
    }

    /// The page's chapters and ticks. Only the page that attached the player sets them; equal ones change nothing,
    /// so the contour does not redraw on unrelated writes.
    func setChapters(_ chapters: [MeetingChapter], marks: [PlayerMark], owner: UUID) {
        guard self.owner == owner, !suspended else { return }
        if chapters != self.chapters { self.chapters = chapters }
        if marks != self.marks { self.marks = marks }
        noteChapter(at: playbackPosition)
    }

    /// Plays from a chapter's start; the transcript follows the seek. A chapter is found by its start, because the
    /// one on the timeline can end earlier than the one that was set (cut to the audio that is left).
    func playChapter(_ chapter: MeetingChapter) {
        guard ready, let shown = shownChapters.first(where: { $0.id == chapter.id }) else { return }
        seek(to: Double(shown.startMilliseconds) / 1_000)
        if !isPlaying { play() }
    }

    /// The chapters on a timeline as long as the audio that is left.
    var shownChapters: [MeetingChapter] {
        guard ready else { return [] }
        return MeetingChapters.cut(chapters, toMilliseconds: Int((duration * 1_000).rounded(.down)))
    }

    /// Sets `currentChapter` in the next main actor turn, only when it differs. Many crossings before that turn (a
    /// seek storm) set it once, to where the last one landed.
    private func noteChapter(at seconds: Double) {
        guard seconds.isFinite else { return }
        chapterPosition = seconds
        guard !chapterPending, chapter(at: seconds) != currentChapter else { return }
        chapterPending = true
        Task { [weak self] in
            guard let self else { return }
            chapterPending = false
            let chapter = chapter(at: chapterPosition)
            if chapter != currentChapter { currentChapter = chapter }
        }
    }

    private func chapter(at seconds: Double) -> MeetingChapter? {
        guard isEngaged else { return nil }
        return MeetingChapters.chapter(
            at: Int((min(max(seconds, 0), duration) * 1_000).rounded(.down)), in: shownChapters)
    }

    /// The player's position on one frame.
    func frame(_ seconds: Double) {
        reader.advance(to: seconds)
        noteChapter(at: seconds)
        // Once for each second of audio, so the words are ready when their line starts.
        if isPlaying, abs(seconds - preparedAt) >= 1 { prepareWords(from: seconds) }
    }

    /// Never while a dictation or a meeting captures.
    private func prepareWords(from seconds: Double) {
        guard let words, ready, canPlay() else { return }
        preparedAt = seconds
        words.prepare(from: seconds)
    }

    /// Plays from a line, or from the word at `location` in it; without `plays` only the playhead moves.
    private func play(line id: String, at location: Int?, plays: Bool) {
        guard let line = reader.line(id) else { return }
        click += 1
        let start = Double(line.startMilliseconds) / 1_000
        guard let words, let location, canPlay() else { return go(to: start, plays: plays) }
        if let word = words.wordStart(id: id, location: location) {
            return go(to: word, plays: plays, isWord: true)
        }
        let click = click
        let wait = Task { [weak self, clickWait] in
            try await Task.sleep(for: clickWait)
            guard let self, self.click == click else { return }
            go(to: start, plays: plays)
        }
        Task { [weak self] in
            _ = await words.timeline(for: id)
            wait.cancel()
            // Another click, a seek, a pause or the end of the wait came first.
            guard let self, self.click == click else { return }
            let word = words.wordStart(id: id, location: location)
            go(to: word ?? start, plays: plays, isWord: word != nil)
        }
    }

    private func go(to seconds: Double, plays: Bool, isWord: Bool = false) {
        seek(to: seconds)
        if plays { play() } else if !isPlaying { armedFromWord = isWord }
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
            playLabel: "Play meeting", pauseLabel: "Pause meeting", armedFromWord: armedFromWord, seeks: seeks,
            segments: shownChapters.map {
                PlayerSegment(
                    start: Double($0.startMilliseconds) / 1_000, end: Double($0.endMilliseconds) / 1_000,
                    title: $0.title, isSpoken: $0.source == .firstWords)
            },
            // A tick at the very end still lies on the bar.
            marks: ready ? marks.filter { $0.time >= 0 && $0.time <= duration } : [], meetingTracks: true)
    }

    var actions: TranscriptPlayerActions {
        TranscriptPlayerActions(
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            seek: { [weak self] in self?.seek(to: $0) },
            setSpeedNotch: { [weak self] in self?.setSpeed(PlaybackSpeed(notch: $0)) },
            scrubbing: { [weak self] in self?.scrub($0) },
            engage: { [weak self] in
                guard let self else { return }
                prepareWords(from: playbackPosition)
            })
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
        armedFromWord = false
        syncReader()
        prepareWords(from: position)
    }

    func setSkipSilences(_ enabled: Bool) {
        guard enabled != skipSilences, !silences.gaps.isEmpty else { return }
        skipSilences = enabled
        if isPlaying { seek(to: playbackPosition) }
    }

    func pause() {
        resumeAfterScrub = false
        // Also while nothing plays: pointing at the player or a click on a word times words too, and this is all a
        // dictation that starts tells this player.
        click += 1
        words?.cancel()
        guard isPlaying else { return }
        position = playbackPosition
        queue.stop()
        isPlaying = false
        syncReader()
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to seconds: Double) {
        guard ready, seconds.isFinite else { return }
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        position = min(max(seconds, 0), duration)
        click += 1
        armedFromWord = false
        seeks += 1
        syncReader()
        if wasPlaying, position < duration { play() }
        prepareWhilePaused()
    }

    /// A paused player shows the words of its new place too, but not of each place a scrub passes.
    private func prepareWhilePaused() {
        if isEngaged, !isPlaying, !isScrubbing { prepareWords(from: position) }
    }

    func skip(by seconds: Double) { seek(to: playbackPosition + seconds) }

    private func scrub(_ active: Bool) {
        isScrubbing = active
        if active {
            let wasPlaying = isPlaying
            pause()
            resumeAfterScrub = wasPlaying
        } else if resumeAfterScrub {
            resumeAfterScrub = false
            play()
        }
        prepareWhilePaused()
    }

    func setSpeed(_ speed: PlaybackSpeed) {
        self.speed = speed
        queue.rate = Float(speed.rate)
        defaults.set(speed.rate, forKey: PlaybackKind.meeting.speedDefaultsKey)
        syncReader()
    }

    func resetSpeed() {
        speed = .normal
        queue.rate = Float(speed.rate)
        syncReader()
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

    func spokenWords(near seconds: Double) -> [String] { words?.spokenWords(near: seconds) ?? [] }

    // A place in the text needs its line, so the rows ask through `reader`.
    func readingHighlight(at seconds: Double) -> ReadingHighlight? { nil }
    func wordStart(at location: Int) -> Double? { nil }

    /// The next or previous word of the line being spoken, and past its ends the next or previous line.
    func wordStart(from seconds: Double, forward: Bool) -> Double? {
        if let word = words?.wordStart(from: seconds, forward: forward), forward ? word > seconds : word < seconds {
            return word
        }
        return reader.lineStart(from: seconds, forward: forward)
    }
}

#if DEBUG
    extension MeetingPlaybackController {
        /// A player over `input` for snapshots and tests, with a drawn contour and no audio. Without a position it was
        /// never played; with one it plays there and stays there, in the chapter there. `isScrolledAway` is the page
        /// after the person scrolled.
        /// The owner of every fixture player, so a test can set its chapters as the page would.
        static let fixtureOwner = UUID()

        static func fixture(
            _ input: MeetingViewInput, at position: Double? = nil, isScrolledAway: Bool = false,
            highlight: ((_ lineID: String, _ seconds: Double) -> ReadingHighlight?)? = nil,
            chapters: [MeetingChapter] = [], marks: [PlayerMark] = []
        ) -> MeetingPlaybackController {
            let playback = MeetingPlaybackController(
                defaults: UserDefaults(suiteName: "io.github.camkeith.halo.meeting-replay-fixture") ?? .standard)
            playback.meetingID = input.id
            playback.owner = fixtureOwner
            playback.duration = Double(input.durationMilliseconds) / 1_000
            for (index, track) in MeetingTrack.allCases.enumerated() {
                playback.envelopes[track] = fixtureEnvelope(
                    input.shownSegments.filter { ($0.speaker == .me) == (track == .me) },
                    milliseconds: input.durationMilliseconds, phase: index)
            }
            playback.chapters = chapters
            playback.marks = marks
            if let position {
                playback.position = position
                playback.isEngaged = true
                playback.isPlaying = true
                playback.currentChapter = playback.chapter(at: position)
            }
            playback.reader.setLines(
                input.shownSegments.map {
                    .init(id: $0.id, startMilliseconds: $0.startMilliseconds, endMilliseconds: $0.endMilliseconds)
                })
            if let highlight { playback.reader.highlight = highlight }
            playback.syncReader()
            if isScrolledAway {
                playback.reader.showsTranscript = true
                playback.reader.userScrolled()
            }
            return playback
        }

        private static func fixtureEnvelope(
            _ segments: [MeetingSegmentInput], milliseconds: Int, phase: Int
        ) -> WaveformEnvelope {
            var peaks = [Float](repeating: 0.004, count: milliseconds * WaveformEnvelope.peaksPerSecond / 1_000)
            for segment in segments {
                let start = segment.startMilliseconds * WaveformEnvelope.peaksPerSecond / 1_000
                let end = segment.endMilliseconds * WaveformEnvelope.peaksPerSecond / 1_000
                for index in max(0, start)..<max(start, min(end, peaks.count)) {
                    let syllable = abs(sin(Double(index + phase * 7) / 9))
                    peaks[index] = Float(0.06 + 0.3 * syllable * abs(sin(Double(index) / 61)))
                }
            }
            return WaveformEnvelope(peaks: peaks)
        }
    }
#endif
