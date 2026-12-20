import HaloCore
import HaloData
import HaloUI

/// When each word of a meeting's lines was said (add-meeting-replay D3), worked out from the meeting's own audio while
/// it plays. The times live here, in memory, and go with the page. One pass runs at a time, and the closure that runs it
/// shares the queue that Retry uses.
@MainActor final class MeetingWordTimes {
    typealias Transcribe = @Sendable (DecryptedAudio, DictationLanguage) async -> [TranscriptWord]?

    /// A line's words, where their clip starts in the meeting, and where the line does.
    nonisolated struct Timed: Sendable {
        var words: WordTimeline
        var startMilliseconds: Int
        var lineMilliseconds: Int

        /// A moment of the clip in meeting seconds. The clip starts a little before its line, and a first word heard
        /// there still starts with the line: before it the line is not lit.
        func seconds(_ milliseconds: Int) -> Double {
            Double(max(startMilliseconds + milliseconds, lineMilliseconds)) / 1_000
        }
    }

    private nonisolated enum Outcome: Sendable {
        case timed(Timed)
        /// The service heard other words, and would again.
        case otherWords
        /// The service gave none, as while its model loads.
        case noAnswer
    }

    private nonisolated struct Line: Equatable, Sendable {
        var id: String
        var track: MeetingTrack
        var startMilliseconds: Int
        var endMilliseconds: Int
        var text: String
    }

    /// Audio on each side of a line, so its first and last words are whole.
    nonisolated static let margin = 200
    /// A longer line shows as spoken whole. Every clip is read into memory.
    static let longestLine = 60_000
    /// How far ahead of the playhead lines are timed: 6.7 seconds at 3x.
    static let ahead = 20_000
    /// Before a line that the service gave no answer for is tried again.
    static let retryInterval = Duration.seconds(5)

    /// A line got its times.
    var onReady: (String) -> Void = { _ in }

    private let transcribe: Transcribe
    private var source: MeetingPlaybackAudio?
    private var language = DictationLanguage.en
    /// In start order.
    private var lines: [Line] = []
    private var indexes: [String: Int] = [:]
    private var times: [String: Timed] = [:]
    /// Lines whose words did not match, so they are not tried again.
    private var untimed: Set<String> = []
    /// When a line without an answer may be tried again.
    private var retryAt: [String: ContinuousClock.Instant] = [:]
    private let now: () -> ContinuousClock.Instant
    private var waiting: [String] = []
    /// Clicks that wait for a line's times, in the order they came. Their lines go first.
    private var clicks: [(id: String, answer: CheckedContinuation<Void, Never>)] = []
    private var running: String?
    private var pass: Task<Void, Never>?
    /// Changes when the running pass no longer counts.
    private var token = 0

    init(now: @escaping () -> ContinuousClock.Instant = { .now }, transcribe: @escaping Transcribe) {
        self.now = now
        self.transcribe = transcribe
    }

    isolated deinit { forget() }

    /// The lines the page shows of the meeting in `source`; nil when the page closes or its audio goes. Other lines,
    /// other words in them or another language start over.
    func use(_ source: MeetingPlaybackAudio?, segments: [MeetingSegment], language: DictationLanguage) {
        let lines = segments.map {
            Line(
                id: $0.id, track: $0.track, startMilliseconds: $0.startMs, endMilliseconds: $0.endMs, text: $0.text)
        }.sorted { $0.startMilliseconds < $1.startMilliseconds }
        if let source, let old = self.source, old.meetingID == source.meetingID, lines == self.lines,
            language == self.language
        {
            return
        }
        forget()
        guard let source else { return }
        self.source = source
        self.language = language
        self.lines = lines
        indexes = Dictionary(zip(lines.map(\.id), lines.indices), uniquingKeysWith: { first, _ in first })
    }

    private func forget() {
        cancel()
        source = nil
        lines = []
        indexes = [:]
        times = [:]
        untimed = []
        retryAt = [:]
    }

    /// Times the lines being spoken at `seconds` and the ones that start soon after.
    func prepare(from seconds: Double) {
        let time = Self.milliseconds(seconds)
        let near = lines[firstLine(after: time - Self.longestLine)...].prefix {
            $0.startMilliseconds <= time + Self.ahead
        }
        waiting = near.filter { $0.endMilliseconds > time }.map(\.id).filter(canTime)
        startNext()
    }

    /// The times of one line, for a click on it: ahead of the lines that wait. Nil when it has none, or after `cancel`.
    func timeline(for id: String) async -> Timed? {
        if times[id] == nil, canTime(id) || running == id {
            await withCheckedContinuation { answer in
                clicks.append((id, answer))
                startNext()
            }
        }
        return times[id]
    }

    /// Stops the running pass and the waiting ones. Finished times stay.
    func cancel() {
        token += 1
        pass?.cancel()
        running = nil
        waiting = []
        let clicks = clicks
        self.clicks = []
        for click in clicks { click.answer.resume() }
    }

    // MARK: Reading the times

    func highlight(id: String, at seconds: Double) -> ReadingHighlight? {
        guard let timed = times[id] else { return nil }
        let time = Self.milliseconds(seconds) - timed.startMilliseconds
        let current = timed.words.current(at: time).map { timed.words.entries[$0] }
        return ReadingHighlight(
            playedUpperBound: timed.words.playedUpperBound(at: time), current: current?.range,
            currentMilliseconds: current.map { $0.endMilliseconds - $0.startMilliseconds } ?? 0)
    }

    /// When the word at `location` in a line starts, in meeting seconds.
    func wordStart(id: String, location: Int) -> Double? {
        guard let timed = times[id] else { return nil }
        // A click after a letter's middle is past it, so the letter before counts too.
        guard
            let index = timed.words.entry(containing: location)
                ?? (location > 0 ? timed.words.entry(containing: location - 1) : nil)
        else { return nil }
        return timed.seconds(timed.words.entries[index].startMilliseconds)
    }

    /// The start of the word after or before `seconds` in the line being spoken there.
    func wordStart(from seconds: Double, forward: Bool) -> Double? {
        guard let timed = timed(at: seconds) else { return nil }
        let time = Self.milliseconds(seconds) - timed.startMilliseconds
        return (forward ? timed.words.start(after: time) : timed.words.start(before: time)).map(timed.seconds)
    }

    /// Up to six words said at `seconds`.
    func spokenWords(near seconds: Double) -> [String] {
        guard let timed = timed(at: seconds) else { return [] }
        return timed.words.words(near: Self.milliseconds(seconds) - timed.startMilliseconds)
    }

    /// The times of the line at `seconds`; of two lines at once, the one that started last.
    private func timed(at seconds: Double) -> Timed? {
        let time = Self.milliseconds(seconds)
        return lines[firstLine(after: time - Self.longestLine)...].prefix { $0.startMilliseconds <= time }
            .last { $0.endMilliseconds > time && times[$0.id] != nil }.flatMap { times[$0.id] }
    }

    // MARK: Passes

    private static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1_000).rounded()) }

    /// The first line that starts at `time` or later. No line that can be timed and is still spoken at a moment started
    /// more than `longestLine` before it, so what follows never looks at the whole call.
    private func firstLine(after time: Int) -> Int {
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].startMilliseconds < time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func canTime(_ id: String) -> Bool {
        guard let source, let index = indexes[id], times[id] == nil, !untimed.contains(id), running != id else {
            return false
        }
        if let retryAt = retryAt[id], now() < retryAt { return false }
        let line = lines[index]
        let length = line.endMilliseconds - line.startMilliseconds
        return length > 0 && length <= Self.longestLine && source.hasTrack(line.track)
    }

    private func startNext() {
        guard running == nil, let source, let id = clicks.first?.id ?? waiting.first, let index = indexes[id] else {
            return
        }
        waiting.removeAll { $0 == id }
        running = id
        let line = lines[index]
        let token = token
        let last = pass
        pass = Task { [weak self, language, transcribe] in
            // A cancelled pass still has its audio until it ends.
            await last?.value
            guard !Task.isCancelled else { return }
            let started = ContinuousClock.now
            let outcome = await Self.time(line, of: source, in: language, with: transcribe)
            let elapsed = (ContinuousClock.now - started) / .milliseconds(1)
            guard let self, self.token == token else { return }
            finish(id, outcome)
            HaloLog.app.info(
                "meeting word times ms=\(Int(elapsed), privacy: .public) ok=\(self.times[id] == nil ? 0 : 1, privacy: .public)"
            )
        }
    }

    private func finish(_ id: String, _ outcome: Outcome) {
        running = nil
        switch outcome {
        case .timed(let timed): times[id] = timed
        case .otherWords: untimed.insert(id)
        case .noAnswer: retryAt[id] = now() + Self.retryInterval
        }
        let answered = clicks.filter { $0.id == id }
        clicks.removeAll { $0.id == id }
        for click in answered { click.answer.resume() }
        if times[id] != nil { onReady(id) }
        startNext()
    }

    /// Reads a line's clip, times its words and matches them to the line.
    @concurrent private static func time(
        _ line: Line, of source: MeetingPlaybackAudio, in language: DictationLanguage, with transcribe: Transcribe
    ) async -> Outcome {
        let perMillisecond = SpeechAudioFormat.sampleRate / 1_000
        let start = max(0, line.startMilliseconds - margin)
        let clip = start * perMillisecond..<(line.endMilliseconds + margin) * perMillisecond
        guard let samples = try? await source.samples(track: line.track, in: clip) else { return .noAnswer }
        let audio = DecryptedAudio(samples: samples)
        // A cancelled pass may still wait behind a long Retry. Its audio does not wait with it. The clip is zeroed
        // before the handler goes, so a cancel that comes after the words zeroes nothing late.
        let words = await withTaskCancellationHandler {
            defer { audio.unload() }
            return Task.isCancelled ? nil : await transcribe(audio, language)
        } onCancel: {
            audio.unload()
        }
        guard let words, !Task.isCancelled else { return .noAnswer }
        let timeline = WordTimeline(shownText: line.text, words: words, language: language)
        guard timeline.isUsable else { return .otherWords }
        return .timed(
            Timed(words: timeline, startMilliseconds: start, lineMilliseconds: line.startMilliseconds))
    }
}
