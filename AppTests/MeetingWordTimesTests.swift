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

    @Test func aLineThatCannotBeTimedIsNotTriedAgain() async throws {
        let call = try await Call()
        defer { call.temporary.remove() }
        // The first pass hears something else, the second one fails.
        let speech = Speech { $0 == 0 ? Self.words("nothing like that at all") : nil }
        let times = MeetingWordTimes(transcribe: speech.transcribe)
        var ready: [String] = []
        times.onReady = { ready.append($0) }
        times.use(
            call.source,
            segments: [
                call.segment("other words", 0, 1_000), call.segment("failed", 1_000, 2_000),
                call.segment("long", 2_000, 62_001), call.segment("no audio", 3_000, 4_000, track: .others),
                call.segment("empty", 5_000, 5_000),
            ], language: .en)
        for _ in 0..<2 {
            for id in ["other words", "failed", "long", "no audio", "empty", "unknown"] {
                #expect(await times.timeline(for: id) == nil)
                #expect(times.highlight(id: id, at: 0.5) == nil)
            }
            times.prepare(from: 0)
        }
        #expect(speech.clips.count == 2)
        #expect(speech.isZeroed)
        #expect(ready.isEmpty)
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
