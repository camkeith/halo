import Foundation
import HaloCore
import HaloUI
import Testing
import os

@testable import Halo
@testable import HaloData

/// The times of a meeting's words (add-meeting-replay D3), with a speech pass the test answers.
@MainActor @Suite struct MeetingWordTimesTests {
    /// Keeps the clips it gets and answers with `answer`, which is given how many came before.
    private final class Speech: Sendable {
        struct State {
            var clips: [DecryptedAudio] = []
            var languages: [DictationLanguage] = []
            var active = 0
            var most = 0
            var gates: [AsyncStream<Void>.Continuation] = []
        }
        let state = OSAllocatedUnfairLock(uncheckedState: State())
        let isHeld: Bool
        let answer: @Sendable (Int) -> [TranscriptWord]?

        init(isHeld: Bool = false, answer: @escaping @Sendable (Int) -> [TranscriptWord]?) {
            self.isHeld = isHeld
            self.answer = answer
        }

        var clips: [DecryptedAudio] { state.withLockUnchecked { $0.clips } }

        var isZeroed: Bool { clips.allSatisfy { $0.isUnloaded } }

        /// Lets the pass that waits go on.
        func release() { state.withLockUnchecked { $0.gates.popLast() }?.finish() }

        var isWaiting: Bool { state.withLockUnchecked { !$0.gates.isEmpty } }

        func transcribe(_ audio: DecryptedAudio, _ language: DictationLanguage) async -> [TranscriptWord]? {
            let (gate, opened) = AsyncStream<Void>.makeStream()
            let number = state.withLockUnchecked {
                $0.clips.append(audio)
                $0.languages.append(language)
                $0.active += 1
                $0.most = max($0.most, $0.active)
                if isHeld { $0.gates.append(opened) }
                return $0.clips.count - 1
            }
            if isHeld { for await _ in gate {} }
            state.withLockUnchecked { $0.active -= 1 }
            return Task.isCancelled ? nil : answer(number)
        }
    }

    private nonisolated static func words(_ text: String, every step: Int = 100, from start: Int = 200)
        -> [TranscriptWord]
    {
        text.split(separator: " ").enumerated().map { index, word in
            TranscriptWord(
                text: String(word), startMilliseconds: start + index * step,
                endMilliseconds: start + (index + 1) * step)
        }
    }

    /// A stored meeting with 100 s on your side and nothing on the other.
    private struct Call {
        let temporary: TemporaryStore
        let source: MeetingPlaybackAudio

        @MainActor init() async throws {
            temporary = try await TemporaryStore()
            let store = temporary.store
            let id = try await store.createMeeting(
                createdAt: Date(), title: "Recorded call", sourceApp: nil, inPerson: false, language: "en",
                calendarSeriesKey: nil, occurrenceDate: nil)
            try await store.beginMeetingJournal(
                id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
            for _ in 0..<100 {
                try await store.appendMeetingAudio(
                    id: id, track: .me, samples: Array(repeating: 0.5, count: SpeechAudioFormat.sampleRate))
            }
            try await store.finishMeetingJournal(id: id, track: .me)
            try await store.setMeetingState(id: id, .done)
            let record = try #require(try await store.meeting(id: id))
            source = try await MeetingPlaybackAudio(record: record, store: store)
        }

        func segment(
            _ id: String, _ start: Int, _ end: Int, _ text: String = "we ship on monday", track: MeetingTrack = .me
        ) -> MeetingSegment {
            MeetingSegment(
                id: id, track: track, pass: .final, startMs: start, endMs: end, text: text, taint: .firstParty,
                gated: false)
        }
    }

    @Test func timesAreInTheMeetingAndTheClipIsTheLineWithAMargin() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech { _ in Self.words("we ship on monday") }
        let times = MeetingWordTimes(transcribe: speech.transcribe)
        times.use(
            call.source, segments: [call.segment("first", 0, 1_000), call.segment("line", 5_000, 6_000)],
            language: .de)
        #expect(times.highlight(id: "line", at: 5.1) == nil && times.wordStart(id: "line", location: 3) == nil)
        let timed = try #require(await times.timeline(for: "line"))
        #expect(timed.startMilliseconds == 4_800)
        #expect(speech.clips.map(\.frameCount) == [1_400 * 16])
        #expect(speech.state.withLockUnchecked { $0.languages } == [.de])

        // "ship" runs from 5.1 s to 5.2 s.
        #expect(times.wordStart(id: "line", location: 4) == 5.1)
        // Past the middle of the last letter.
        #expect(times.wordStart(id: "line", location: 17) == 5.3)
        let highlight = try #require(times.highlight(id: "line", at: 5.15))
        #expect(highlight.current == NSRange(location: 3, length: 4) && highlight.playedUpperBound == 7)
        #expect(highlight.currentMilliseconds == 100)
        #expect(times.highlight(id: "line", at: 4.9)?.playedUpperBound == 0)
        #expect(times.wordStart(from: 5.15, forward: true) == 5.2)
        #expect(times.spokenWords(near: 5.15).contains("ship"))
        #expect(times.spokenWords(near: 3).isEmpty && times.wordStart(from: 3, forward: true) == nil)

        // The meeting starts where this line does, so its clip has no margin before it.
        #expect(await times.timeline(for: "first")?.startMilliseconds == 0)
        #expect(speech.clips.last?.frameCount == 1_200 * 16)
        #expect(speech.isZeroed)
    }

    @Test func aLineWithOtherWordsIsNotTriedAgain() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech { _ in Self.words("nothing like that at all") }
        var now = ContinuousClock.now
        let times = MeetingWordTimes(now: { now }, transcribe: speech.transcribe)
        var ready: [String] = []
        times.onReady = { ready.append($0) }
        times.use(
            call.source,
            segments: [
                call.segment("other words", 0, 1_000), call.segment("silent", 1_000, 2_000),
                call.segment("long", 2_000, 62_001), call.segment("no audio", 3_000, 4_000, track: .others),
                call.segment("empty", 5_000, 5_000),
            ], language: .en)
        for _ in 0..<2 {
            for id in ["other words", "silent", "long", "no audio", "empty", "unknown"] {
                #expect(await times.timeline(for: id) == nil)
                #expect(times.highlight(id: id, at: 0.5) == nil)
            }
            times.prepare(from: 0)
            // Not after the wait for a line without an answer either.
            now += MeetingWordTimes.retryInterval * 2
        }
        #expect(speech.clips.count == 2)
        #expect(speech.isZeroed)
        #expect(ready.isEmpty)
    }

    /// A line without an answer waits before it is asked again, but not once its transcript is new.
    @Test func aNewTranscriptIsAskedAtOnce() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech { $0 == 0 ? nil : Self.words("we ship on monday") }
        let now = ContinuousClock.now
        let times = MeetingWordTimes(now: { now }, transcribe: speech.transcribe)
        times.use(call.source, segments: [call.segment("a", 0, 1_000, "we ship on sunday")], language: .en)
        #expect(await times.timeline(for: "a") == nil)
        times.use(call.source, segments: [call.segment("a", 0, 1_000)], language: .en)
        #expect(await times.timeline(for: "a") != nil)
        #expect(speech.clips.count == 2 && speech.isZeroed)
    }

    /// While the speech model loads the service gives no words. The lines get theirs later, and are not asked for
    /// again and again until then.
    @Test func aLineWithoutAnAnswerIsTriedAgainLater() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech { $0 < 2 ? nil : Self.words("we ship on monday") }
        var now = ContinuousClock.now
        let times = MeetingWordTimes(now: { now }, transcribe: speech.transcribe)
        var ready: [String] = []
        times.onReady = { ready.append($0) }
        times.use(
            call.source, segments: [call.segment("a", 0, 1_000), call.segment("b", 1_000, 2_000)], language: .en)
        for _ in 0..<5 {
            times.prepare(from: 0)
            #expect(await times.timeline(for: "a") == nil)
            #expect(await times.timeline(for: "b") == nil)
        }
        #expect(speech.clips.count == 2 && ready.isEmpty)
        now += MeetingWordTimes.retryInterval
        times.prepare(from: 0)
        #expect(await eventually { ready == ["a", "b"] })
        #expect(speech.clips.count == 4 && speech.isZeroed)
    }

    /// The clip starts before its line, so the first word can be heard there. Its start is then the line's.
    @Test func aFirstWordHeardBeforeItsLineStartsWithIt() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        // The clip starts at 4.8 s, so "we" is heard at 4.9 s.
        let speech = Speech { _ in Self.words("we ship on monday", every: 200, from: 100) }
        let times = MeetingWordTimes(transcribe: speech.transcribe)
        times.use(call.source, segments: [call.segment("line", 5_000, 6_000)], language: .en)
        _ = await times.timeline(for: "line")
        #expect(times.wordStart(id: "line", location: 0) == 5)
        #expect(times.wordStart(from: 5.05, forward: false) == 5)
        #expect(times.wordStart(id: "line", location: 4) == 5.1)
    }

    @Test func linesAheadAreTimedOneAtATimeAndAClickGoesFirst() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech(isHeld: true) { _ in Self.words("we ship on monday") }
        let times = MeetingWordTimes(transcribe: speech.transcribe)
        var ready: [String] = []
        times.onReady = { ready.append($0) }
        times.use(
            call.source,
            segments: [
                call.segment("over", 0, 9_000), call.segment("now", 9_000, 11_000),
                call.segment("next", 29_900, 31_000), call.segment("soon", 30_000, 31_000),
                call.segment("later", 30_001, 32_000), call.segment("clicked", 80_000, 81_000),
            ], language: .en)
        times.prepare(from: 10)
        #expect(await eventually { speech.isWaiting })
        let click = Task { await times.timeline(for: "clicked") }
        await Task.yield()
        for _ in 0..<4 {
            #expect(await eventually { speech.isWaiting })
            speech.release()
        }
        #expect(await click.value != nil)
        #expect(await eventually { ready.count == 4 })
        #expect(ready == ["now", "clicked", "next", "soon"])
        #expect(speech.state.withLockUnchecked { $0.most } == 1)
        #expect(!speech.isWaiting)
    }

    @Test func cancelStopsTheWaitingLinesAndKeepsWhatIsDone() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech(isHeld: true) { _ in Self.words("we ship on monday") }
        let times = MeetingWordTimes(transcribe: speech.transcribe)
        times.use(
            call.source,
            segments: [call.segment("a", 0, 1_000), call.segment("b", 1_000, 2_000), call.segment("c", 2_000, 3_000)],
            language: .en)
        times.prepare(from: 0)
        #expect(await eventually { speech.isWaiting })
        speech.release()
        #expect(await eventually { speech.clips.count == 2 && speech.isWaiting })
        #expect(times.highlight(id: "a", at: 0.1) != nil)
        let click = Task { await times.timeline(for: "c") }
        await Task.yield()
        times.cancel()
        #expect(await click.value == nil)
        #expect(await eventually { speech.isZeroed })
        try await Task.sleep(for: .milliseconds(50))
        #expect(speech.clips.count == 2)
        #expect(times.highlight(id: "a", at: 0.1) != nil && times.highlight(id: "b", at: 1.1) == nil)
        // A cancelled line was not a failed one.
        times.prepare(from: 1)
        #expect(await eventually { speech.clips.count == 3 && speech.isWaiting })
        speech.release()
        #expect(await eventually { times.highlight(id: "b", at: 1.1) != nil })
        times.cancel()
    }

    @Test func otherWordsAnotherSourceAndNoneStartOver() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let speech = Speech { _ in Self.words("we ship on monday") }
        let times = MeetingWordTimes(transcribe: speech.transcribe)
        let line = call.segment("line", 0, 1_000)
        times.use(call.source, segments: [line], language: .en)
        #expect(await times.timeline(for: "line") != nil)
        times.use(call.source, segments: [line], language: .en)
        #expect(times.highlight(id: "line", at: 0.1) != nil)
        times.use(call.source, segments: [call.segment("line", 0, 1_000, "we ship on tuesday")], language: .en)
        #expect(times.highlight(id: "line", at: 0.1) == nil)
        #expect(await times.timeline(for: "line") != nil)
        times.use(call.source, segments: [call.segment("line", 0, 1_000, "we ship on tuesday")], language: .de)
        #expect(times.highlight(id: "line", at: 0.1) == nil)
        times.use(nil, segments: [], language: .en)
        #expect(times.highlight(id: "line", at: 0.1) == nil && times.spokenWords(near: 0.1).isEmpty)
        times.prepare(from: 0)
        #expect(await times.timeline(for: "line") == nil)
        #expect(speech.clips.count == 2)
    }

    /// A pass that the service answers after the page closed leaves nothing.
    @Test func aPassThatEndsAfterThePageClosedLeavesNothing() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        // It ignores the cancel: the stream ends only when the task does, and the answer is always words.
        let answered = OSAllocatedUnfairLock(initialState: false)
        let started = OSAllocatedUnfairLock<DecryptedAudio?>(uncheckedState: nil)
        let times = MeetingWordTimes { audio, _ in
            started.withLockUnchecked { $0 = audio }
            while !Task.isCancelled { await Task.yield() }
            answered.withLock { $0 = true }
            return Self.words("we ship on monday")
        }
        var ready = 0
        times.onReady = { _ in ready += 1 }
        let line = call.segment("line", 0, 1_000)
        times.use(call.source, segments: [line], language: .en)
        times.prepare(from: 0)
        #expect(await eventually { started.withLockUnchecked { $0 != nil } })
        times.use(nil, segments: [], language: .en)
        #expect(await eventually { answered.withLock { $0 } })
        #expect(await eventually { started.withLockUnchecked { $0?.isUnloaded == true } })
        try await Task.sleep(for: .milliseconds(50))
        #expect(ready == 0 && times.highlight(id: "line", at: 0.1) == nil)
    }

    /// A pass that waits behind a long Retry does not hear the cancel until then; its audio is gone at once.
    @Test func aCancelledPassLetsGoOfItsAudioAtOnce() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        let (retry, ended) = AsyncStream<Void>.makeStream()
        let queue = Task.detached { for await _ in retry {} }
        let clips = OSAllocatedUnfairLock<[DecryptedAudio]>(uncheckedState: [])
        let times = MeetingWordTimes { audio, _ in
            clips.withLockUnchecked { $0.append(audio) }
            // A task's value is waited for also after a cancel.
            await queue.value
            return nil
        }
        times.use(call.source, segments: [call.segment("line", 0, 1_000)], language: .en)
        times.prepare(from: 0)
        #expect(await eventually { clips.withLockUnchecked { $0.count } == 1 })
        let audio = try #require(clips.withLockUnchecked { $0.first })
        #expect(!audio.isUnloaded)
        times.cancel()
        #expect(audio.isUnloaded)
        // The next clip is not read before the cancelled pass has ended.
        times.prepare(from: 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(clips.withLockUnchecked { $0.count } == 1)
        ended.finish()
        #expect(await eventually { clips.withLockUnchecked { $0.count } == 2 })
        times.use(nil, segments: [], language: .en)
    }

    /// Both sides at once: the line that started last is the one whose words the player names, and each line is heard
    /// on its own side.
    @Test func twoLinesAtOnceAreHeardOnTheirOwnSides() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: "Recorded call", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for (track, level) in [(MeetingTrack.me, Float(0.25)), (.others, 0.75)] {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
            for _ in 0..<4 {
                try await store.appendMeetingAudio(
                    id: id, track: track, samples: Array(repeating: level, count: SpeechAudioFormat.sampleRate))
            }
            try await store.finishMeetingJournal(id: id, track: track)
        }
        try await store.setMeetingState(id: id, .done)
        let source = try await MeetingPlaybackAudio(record: try #require(try await store.meeting(id: id)), store: store)
        let times = MeetingWordTimes { audio, _ in
            let level = audio.withSamples(in: 1_000..<1_001) { $0[0] } ?? 0
            return Self.words(level < 0.5 ? "we ship on monday" : "please call jon today")
        }
        func segment(_ id: String, _ start: Int, _ text: String, _ track: MeetingTrack) -> MeetingSegment {
            MeetingSegment(
                id: id, track: track, pass: .final, startMs: start, endMs: 3_000, text: text, taint: .firstParty,
                gated: false)
        }
        times.use(
            source,
            segments: [
                segment("mine", 1_000, "we ship on monday", .me),
                segment("theirs", 1_200, "please call jon today", .others),
            ], language: .en)
        #expect(await times.timeline(for: "mine") != nil)
        #expect(await times.timeline(for: "theirs") != nil)
        #expect(times.spokenWords(near: 1.25).first == "please")
        #expect(times.wordStart(from: 1.25, forward: true) == 1.3)
    }

    /// What is asked each second of playback looks at the lines near the playhead only.
    @Test func askingAheadInALongCallCostsTheSame() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        func elapsed(lines: Int) -> Duration {
            let times = MeetingWordTimes { _, _ in nil }
            // No line has audio on this side, so nothing starts.
            times.use(
                call.source,
                segments: (0..<lines).map {
                    call.segment("\($0)", $0 * 1_000, $0 * 1_000 + 900, track: .others)
                }, language: .en)
            let middle = Double(lines) / 2
            let start = ContinuousClock.now
            for _ in 0..<500 {
                times.prepare(from: middle)
                _ = times.spokenWords(near: middle)
            }
            return ContinuousClock.now - start
        }
        _ = elapsed(lines: 200)
        let short = elapsed(lines: 200)
        let long = elapsed(lines: 30_000)
        #expect(long < short * 5 + timingBudget(.milliseconds(5)), "short \(short), long \(long)")
    }
}
