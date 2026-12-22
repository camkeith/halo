import AVFoundation
import AppKit
import HaloCore
import HaloPlatform
import SwiftUI
import Testing

@testable import Halo
@testable import HaloData
@testable import HaloUI

/// The transcript following a meeting's playback, in the app (add-meeting-replay). `MeetingReplayReaderTests` covers
/// the reader itself.
@MainActor @Suite(.serialized) struct MeetingReplayTests {
    private final class Output: MeetingAudioOutput {
        var rate: Float = 1
        var playedFrames: Int?
        var onInterruption: (@MainActor () -> Void)?
        var finish: [@MainActor @Sendable (MeetingTrack) -> Void] = []
        var fails = false
        func setVolume(_ volume: Float, for track: MeetingTrack) {}
        func schedule(
            me: AVAudioPCMBuffer, others: AVAudioPCMBuffer,
            finished: @escaping @MainActor @Sendable (MeetingTrack) -> Void
        ) throws {
            if fails { throw MeetingPlaybackError.invalidBuffer }
            finish.append(finished)
        }
        func start() throws {}
        func stop() { finish = [] }
    }

    /// Two seconds of both tracks, and a page that plays them.
    private struct Recorded {
        let temporary: TemporaryStore
        let id: String
        let output = Output()
        let playback: MeetingPlaybackController
        let page: MeetingPageModel

        @MainActor init(
            final: [LiveTranscriptSegment], live: [MeetingTrack: [MeetingSegmentDraft]] = [:], speech: Speech? = nil,
            seconds: Int = 2, language: String = "en", summaries: Bool = false,
            prepare: (@MainActor (LocalStore, String, MeetingPlaybackController) async throws -> Void)? = nil
        ) async throws {
            temporary = try await TemporaryStore()
            let store = temporary.store
            let created = Date()
            id = try await store.createMeeting(
                createdAt: created, title: "Recorded call", sourceApp: nil, inPerson: false, language: language,
                calendarSeriesKey: nil, occurrenceDate: nil)
            for track in MeetingTrack.allCases {
                try await store.beginMeetingJournal(
                    id: id, track: track, startOffsetMs: 0, createdAt: created, audioExpiresAt: nil)
                for _ in 0..<seconds {
                    try await store.appendMeetingAudio(
                        id: id, track: track, samples: Array(repeating: 0.5, count: SpeechAudioFormat.sampleRate))
                }
                try await store.finishMeetingJournal(id: id, track: track)
            }
            for (track, segments) in live {
                try await store.insertLiveSegments(meetingID: id, track: track, segments: segments, onSpeakers: false)
            }
            try await store.setMeetingState(
                id: id, .processing, endedAt: created, durationMs: seconds * 1_000, autoStopReason: nil)
            try await Self.commit(final, id: id, store: store)
            playback = MeetingPlaybackController(
                queue: MeetingPlaybackQueue(output: output),
                words: speech.map { speech in
                    MeetingWordTimes { audio, language in await speech.transcribe(audio, language) }
                }, defaults: LibraryTestStore.defaults())
            // The tests that let a click wait too long say so.
            playback.clickWait = .seconds(60)
            var context = MeetingPageContext(
                store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
                downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
            context.playback = playback
            if summaries {
                // The page reads the summary; no model writes one here.
                let name = "halo-replay-summaries-\(UUID().uuidString)"
                context.summaries = MeetingSummaries(
                    summarizer: MeetingSummarizer(
                        .init(
                            store: store, service: FakeSummaryService([]), model: { .missing },
                            isRecording: { false }, settings: MeetingSettings(defaults: UserDefaults(suiteName: name)!))
                    ),
                    editor: MeetingSummaryEditor(store: store, undoManager: { nil }),
                    machine: { .init(model: .missing, memoryBytes: 0, freeBytes: 0) }, openModels: {},
                    window: { nil })
            }
            try await prepare?(store, id, playback)
            page = MeetingPageModel(id: id, context: context)
            page.start()
            let playback = playback
            try #require(await eventually { playback.ready })
        }

        static func commit(_ segments: [LiveTranscriptSegment], id: String, store: LocalStore) async throws {
            try await store.commitFinalTranscript(
                id: id,
                tracks: [
                    .me: MeetingTranscript(
                        segments: segments, engine: .ultra, audioMilliseconds: 2_000, decodeMilliseconds: 1)
                ])
        }

        @MainActor var shown: [String] { (page.input?.shownSegments ?? []).map(\.id) }

        @MainActor func close() {
            page.stop()
            temporary.remove()
        }
    }

    /// Recognizes a line's own words, 100 ms each, when the test lets it.
    private actor Speech {
        private(set) var passes = 0
        private(set) var cancelled = 0
        private(set) var languages: [DictationLanguage] = []
        private var isOpen: Bool
        private let words: [String]

        init(_ words: String, isOpen: Bool = true) {
            self.words = words.split(separator: " ").map(String.init)
            self.isOpen = isOpen
        }

        func open() { isOpen = true }

        func transcribe(_ audio: DecryptedAudio, _ language: DictationLanguage) async -> [TranscriptWord]? {
            passes += 1
            languages.append(language)
            while !isOpen, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            if Task.isCancelled {
                cancelled += 1
                return nil
            }
            return words.enumerated().map { index, word in
                TranscriptWord(
                    text: word, startMilliseconds: 200 + index * 100, endMilliseconds: 300 + index * 100)
            }
        }
    }

    private static func final(_ start: Int, _ end: Int, _ text: String) -> LiveTranscriptSegment {
        .init(startMilliseconds: start, endMilliseconds: end, text: text)
    }

    // MARK: The controller

    @Test func aLinePlaysFromItsStartAndTheEndReturnsToRest() async throws {
        let call = try await Recorded(
            final: [Self.final(0, 800, "Good morning"), Self.final(1_250, 1_900, "We ship on Monday")])
        defer { call.close() }
        let reader = call.playback.reader
        #expect(reader.isAvailable && !reader.isPlaying)
        reader.play(try #require(call.shown.last), nil, false)
        #expect(call.playback.playbackPosition == 1.25 && !call.playback.isPlaying)
        reader.play(try #require(call.shown.first), nil, true)
        #expect(call.playback.playbackPosition == 0 && reader.isPlaying)
        // A line that is chosen while the meeting plays plays on from there.
        reader.play(try #require(call.shown.last), nil, true)
        #expect(call.playback.playbackPosition == 1.25 && reader.isPlaying)

        let view = ReadingTextView(usingTextLayoutManager: true)
        view.string = "We ship on Monday"
        reader.register(view, lineID: try #require(call.shown.last))
        call.playback.frame(0.5)
        #expect(view.appliedBound == 0)
        call.playback.frame(1.3)
        #expect(view.appliedBound == 17)
        reader.toggle()
        #expect(!reader.isPlaying && view.appliedBound == 17)
        reader.toggle()
        try await Self.playOut(call)
        #expect(await eventually { !reader.isPlaying })
        #expect(view.appliedBound == -1)
    }

    /// Playback follows the lines the page shows: no live line that a final one replaced, and none past the audio.
    @Test func theReaderHasTheShownLinesThatTheAudioReaches() async throws {
        // The final pass removes its track's live lines, so this one is stored after it.
        let call = try await Recorded(
            final: [Self.final(0, 800, "Good morning"), Self.final(2_000, 2_600, "Past the end")],
            live: [.others: [MeetingSegmentDraft(startMs: 900, endMs: 1_500, text: "Hello")]])
        defer { call.close() }
        try await call.temporary.store.insertLiveSegments(
            meetingID: call.id, track: .me,
            segments: [MeetingSegmentDraft(startMs: 0, endMs: 700, text: "Good mourning")], onSpeakers: false)
        // The page reads again by itself, and a read of the test's own can end before that one.
        func shows(_ text: String) -> Bool { call.page.input?.segments.contains { $0.text == text } == true }
        try #require(await eventually { shows("Good mourning") })
        let input = try #require(call.page.input)
        #expect(Set(input.shownSegments.map(\.text)) == ["Good morning", "Hello", "Past the end"])
        let hidden = try #require(input.segments.first { $0.text == "Good mourning" })
        #expect(!input.shownSegments.contains(hidden))
        for segment in input.segments {
            let isShown = input.shownSegments.contains(segment) && segment.startMilliseconds < 2_000
            #expect((call.playback.reader.line(segment.id) != nil) == isShown)
        }
    }

    /// The audio device goes, or cannot start: the rows and the keys know that nothing plays.
    @Test func aLostDeviceStopsTheReader() async throws {
        let call = try await Recorded(final: [Self.final(0, 800, "Good morning")])
        defer { call.close() }
        let reader = call.playback.reader
        call.playback.play()
        #expect(reader.isPlaying)
        call.output.onInterruption?()
        #expect(!call.playback.isPlaying && !reader.isPlaying && reader.isAvailable)
        call.output.fails = true
        call.playback.play()
        #expect(await eventually { call.playback.unavailable })
        #expect(!reader.isPlaying && !reader.isAvailable)
    }

    /// A new final transcript can hear other words at the same times; its lines have other ids.
    @Test func aNewTranscriptReplacesTheLinesAndInvalidationEmptiesThem() async throws {
        let call = try await Recorded(final: [Self.final(0, 800, "Good morning")])
        defer { call.close() }
        let reader = call.playback.reader
        let old = try #require(call.shown.first)
        #expect(reader.line(old) != nil)
        try await Recorded.commit([Self.final(0, 800, "Good mourning")], id: call.id, store: call.temporary.store)
        // The page reads again by itself, and a read of the test's own can end before that one.
        try #require(await eventually { call.shown.first.map { $0 != old } == true })
        let new = try #require(call.shown.first)
        #expect(reader.line(old) == nil && reader.line(new) != nil)
        call.playback.invalidate([call.id])
        #expect(reader.line(new) == nil && !reader.isAvailable)
    }

    // MARK: Words

    private static func words(_ speech: Speech) async throws -> (call: Recorded, first: String, second: String) {
        let call = try await Recorded(
            final: [final(0, 800, "Good morning"), final(1_000, 1_900, "We ship on Monday")], speech: speech)
        return (call, try #require(call.shown.first), try #require(call.shown.last))
    }

    @Test func theLineBeingSpokenDarkensWordByWordOnceItHasTimes() async throws {
        let speech = Speech("We ship on Monday", isOpen: false)
        let (call, _, second) = try await Self.words(speech)
        defer { call.close() }
        let view = ReadingTextView(usingTextLayoutManager: true)
        view.string = "We ship on Monday"
        call.playback.reader.register(view, lineID: second)
        call.playback.seek(to: 1.15)
        call.playback.play()
        call.playback.frame(1.15)
        // Until then the whole line is spoken.
        #expect(view.appliedBound == 17)
        await speech.open()
        // The clip starts at 0.8 s, so "ship" runs from 1.1 s to 1.2 s.
        #expect(await eventually { view.appliedBound == 7 })
        call.playback.frame(1.25)
        #expect(view.appliedBound == 10)
        #expect(call.playback.spokenWords(near: 1.15).contains("ship"))
        #expect(call.playback.wordStart(from: 1.15, forward: true) == 1.2)
    }

    @Test func aClickOnAWordPlaysOnFromItAndWhilePausedMovesOnlyThePlayhead() async throws {
        let speech = Speech("We ship on Monday")
        let (call, first, second) = try await Self.words(speech)
        defer { call.close() }
        let (playback, reader) = (call.playback, call.playback.reader)
        // Location 4 is in "ship", which is said at 1.1 s.
        reader.play(second, 4, false)
        #expect(await eventually { playback.playbackPosition == 1.1 })
        #expect(!playback.isPlaying && playback.state?.armedFromWord == true)
        playback.play()
        #expect(playback.isPlaying && playback.playbackPosition == 1.1 && playback.state?.armedFromWord == false)
        // A known time is used at once.
        reader.play(second, 12, true)
        #expect(playback.isPlaying && playback.playbackPosition == 1.3)
        playback.pause()
        reader.play(second, 4, false)
        #expect(playback.state?.armedFromWord == true)
        playback.seek(to: 0.5)
        #expect(playback.state?.armedFromWord == false)
        // "Good morning" does not match what was heard, so its line starts.
        reader.play(first, 7, true)
        #expect(await eventually { playback.isPlaying })
        #expect(playback.playbackPosition == 0)
    }

    @Test func theLastClickWinsAndPauseDropsIt() async throws {
        let speech = Speech("We ship on Monday", isOpen: false)
        let (call, first, second) = try await Self.words(speech)
        defer { call.close() }
        let (playback, reader) = (call.playback, call.playback.reader)
        playback.play()
        reader.play(first, 7, true)
        reader.play(second, 4, true)
        await speech.open()
        #expect(await eventually { playback.playbackPosition == 1.1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(playback.playbackPosition == 1.1 && playback.isPlaying)

        let held = Speech("We ship on Monday", isOpen: false)
        let (paused, _, line) = try await Self.words(held)
        defer { paused.close() }
        paused.playback.play()
        paused.playback.reader.play(line, 4, true)
        paused.playback.pause()
        await held.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(paused.playback.playbackPosition == 0 && !paused.playback.isPlaying)

        let late = Speech("We ship on Monday", isOpen: false)
        let (sought, _, last) = try await Self.words(late)
        defer { sought.close() }
        sought.playback.reader.play(last, 4, true)
        sought.playback.seek(to: 0.5)
        await late.open()
        #expect(await eventually { sought.playback.wordStart(from: 1.15, forward: true) == 1.2 })
        #expect(sought.playback.playbackPosition == 0.5 && !sought.playback.isPlaying)
    }

    /// Lines past the first 20 seconds get their words as the call plays, in the call's language.
    @Test func laterLinesAreTimedAsTheCallPlays() async throws {
        let speech = Speech("We ship on Monday")
        let call = try await Recorded(
            final: [Self.final(1_000, 1_900, "We ship on Monday"), Self.final(30_000, 30_900, "We ship on Monday")],
            speech: speech, seconds: 32, language: "de")
        defer { call.close() }
        let playback = call.playback
        playback.play()
        #expect(await eventually { !playback.spokenWords(near: 1.15).isEmpty })
        playback.frame(9.5)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await speech.passes == 1)
        playback.frame(10.6)
        #expect(await eventually { !playback.spokenWords(near: 30.15).isEmpty })
        #expect(await speech.languages == [.de, .de])
        // Past the last word the arrow goes on to the next line, and before the first one to the line before.
        #expect(playback.wordStart(from: 1.35, forward: true) == 30)
        #expect(playback.wordStart(from: 30, forward: false) == 1)
    }

    /// The times can stand behind a Retry of a long dictation. The click goes to its line then, and the times that come
    /// later move nothing.
    @Test(arguments: [true, false]) func aClickOnAWordDoesNotWaitLong(_ plays: Bool) async throws {
        let speech = Speech("We ship on Monday", isOpen: false)
        let (call, _, second) = try await Self.words(speech)
        defer { call.close() }
        let (playback, reader) = (call.playback, call.playback.reader)
        playback.clickWait = .milliseconds(50)
        reader.play(second, 4, plays)
        #expect(playback.playbackPosition == 0)
        #expect(await eventually { playback.playbackPosition == 1 })
        #expect(playback.isPlaying == plays && playback.state?.armedFromWord == false)
        await speech.open()
        #expect(await eventually { !playback.spokenWords(near: 1.15).isEmpty })
        #expect(playback.playbackPosition == 1)

        // A seek, a pause and another click each end the wait.
        playback.pause()
        let held = Speech("We ship on Monday", isOpen: false)
        let (other, _, line) = try await Self.words(held)
        defer { other.close() }
        other.playback.clickWait = .milliseconds(200)
        other.playback.reader.play(line, 4, false)
        other.playback.seek(to: 0.5)
        try await Task.sleep(for: .milliseconds(400))
        #expect(other.playback.playbackPosition == 0.5)
        other.playback.reader.play(line, 4, false)
        other.playback.pause()
        try await Task.sleep(for: .milliseconds(400))
        #expect(other.playback.playbackPosition == 0.5)
        // A time's own click, which has no word, counts too.
        other.playback.reader.play(line, 4, false)
        other.playback.reader.play(try #require(other.shown.first), nil, false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(other.playback.playbackPosition == 0)
    }

    /// Paused, the words of the new place are timed too; while the playhead is dragged, not those it passes.
    @Test(arguments: [true, false]) func aSeekWhilePausedTimesTheNewPlace(_ scrubs: Bool) async throws {
        let speech = Speech("We ship on Monday")
        let (call, _, _) = try await Self.words(speech)
        defer { call.close() }
        let playback = call.playback
        playback.seek(to: 1.15)
        playback.play()
        #expect(await eventually { !playback.spokenWords(near: 1.15).isEmpty })
        playback.pause()
        // The line before has ended, so only a seek into it asks for it.
        #expect(await speech.passes == 1)
        if scrubs { playback.actions.scrubbing(true) }
        playback.seek(to: 0.1)
        if scrubs {
            try await Task.sleep(for: .milliseconds(100))
            #expect(await speech.passes == 1)
            playback.actions.scrubbing(false)
        }
        var passes = 0
        for _ in 0..<200 where passes < 2 {
            passes = await speech.passes
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(passes == 2 && !playback.isPlaying)
    }

    /// Pointing at the player and clicking a word time words while nothing plays, and a dictation that starts then
    /// reaches this player through `pause` only.
    @Test func noWordIsTimedWhileADictationCaptures() async throws {
        let speech = Speech("We ship on Monday", isOpen: false)
        let (call, _, second) = try await Self.words(speech)
        defer { call.close() }
        let playback = call.playback
        playback.canPlay = { false }
        playback.actions.engage()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await speech.passes == 0)

        playback.canPlay = { true }
        playback.actions.engage()
        #expect(await eventuallyAsync { await speech.passes == 1 })
        playback.canPlay = { false }
        playback.pause()
        #expect(await eventuallyAsync { await speech.cancelled == 1 })
        playback.actions.engage()
        playback.frame(1.2)
        playback.reader.play(second, 4, false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await speech.passes == 1)

        playback.canPlay = { true }
        playback.play()
        #expect(await eventuallyAsync { await speech.passes == 2 })
        playback.pause()
        #expect(await eventuallyAsync { await speech.cancelled == 2 })
    }

    @Test func redactionAndALeftPageDropTheTimes() async throws {
        let (call, _, second) = try await Self.words(Speech("We ship on Monday"))
        defer { call.close() }
        call.playback.reader.play(second, 4, false)
        #expect(await eventually { call.playback.playbackPosition == 1.1 })
        #expect(!call.playback.spokenWords(near: 1.15).isEmpty)
        call.playback.invalidate([call.id])
        #expect(call.playback.spokenWords(near: 1.15).isEmpty)
    }

    // MARK: Chapters

    /// Two chapters on the 2 s recording, and a third that starts after its audio.
    private static let chapters = [
        MeetingChapter(startMilliseconds: 0, endMilliseconds: 1_000, title: "Mornings", source: .topic),
        MeetingChapter(startMilliseconds: 1_000, endMilliseconds: 2_500, title: "Shipping", source: .topic),
        MeetingChapter(startMilliseconds: 2_500, endMilliseconds: 3_000, title: "Hiring", source: .topic),
    ]

    /// The player without its page, owned by the test: the page sets its own chapters once it reads a summary.
    private static func own(_ call: Recorded) async throws -> UUID {
        call.page.stop()
        let owner = UUID()
        call.playback.attach(id: call.id, owner: owner, invalidatePage: {})
        let snapshot = try #require(try await call.temporary.store.meetingPlaybackSnapshot(id: call.id))
        call.playback.present(
            snapshot.record, segments: snapshot.segments, shown: Set(snapshot.segments.map(\.id)), owner: owner,
            store: call.temporary.store)
        try #require(await eventually { call.playback.ready })
        return owner
    }

    /// Plays the rest of the audio out: every chunk the queue schedules finishes on both tracks, also the ones it
    /// schedules while earlier ones finish, until the playback ends. The queue reads a chunk a second and schedules
    /// each after its read, so a slower Mac may have scheduled only the first when it starts.
    private static func playOut(_ call: Recorded) async throws {
        var finished = 0
        while call.playback.isPlaying {
            try #require(await eventually { call.output.finish.count > finished || !call.playback.isPlaying })
            let scheduled = call.output.finish
            guard scheduled.count > finished else { continue }
            let new = scheduled[finished...]
            finished = scheduled.count
            for finish in new { for track in MeetingTrack.allCases { finish(track) } }
        }
    }

    @MainActor private final class Changes { var count = 0 }

    /// Counts each change of what `read` reads.
    private static func watch(_ read: @escaping @MainActor @Sendable () -> Void, _ changes: Changes) {
        withObservationTracking {
            read()
        } onChange: {
            Task { @MainActor in
                changes.count += 1
                watch(read, changes)
            }
        }
    }

    /// A few main actor turns, so a change that was coming has come.
    private static func settle() async {
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private static func calls() async throws -> Recorded {
        try await Recorded(final: [Self.final(0, 800, "Good morning"), Self.final(1_250, 1_900, "We ship on Monday")])
    }

    @Test func theAudioThatIsLeftCutsTheChaptersAndTicks() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let marks = [
            PlayerMark(time: 0.5, kind: .decision), PlayerMark(time: 2, kind: .actionItem),
            PlayerMark(time: 2.5, kind: .decision),
        ]
        call.playback.setChapters(Self.chapters, marks: marks, owner: owner)
        let state = try #require(call.playback.state)
        #expect(state.segments.map(\.title) == ["Mornings", "Shipping"])
        #expect(state.segments.last?.end == state.duration && state.duration == 2)
        #expect(state.segments.allSatisfy { $0.end <= state.duration && !$0.isSpoken })
        #expect(state.marks == Array(marks.prefix(2)))
        // A recording with one chapter left shows none.
        call.playback.setChapters(Array(Self.chapters.suffix(2)), marks: [], owner: owner)
        #expect(call.playback.state?.segments.isEmpty == true && call.playback.shownChapters.isEmpty)
    }

    @Test func onlyThePageThatOwnsThePlayerSetsItsChapters() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        call.playback.setChapters(Self.chapters, marks: [], owner: owner)
        call.playback.setChapters([], marks: [PlayerMark(time: 1, kind: .decision)], owner: UUID())
        #expect(call.playback.chapters == Self.chapters && call.playback.marks.isEmpty)
        // Equal chapters change nothing that is observed.
        let changes = Changes()
        let playback = call.playback
        Self.watch(
            {
                _ = playback.chapters
                _ = playback.marks
            }, changes)
        call.playback.setChapters(Self.chapters, marks: [], owner: owner)
        await Self.settle()
        #expect(changes.count == 0)
        // A player that was cleared drops them.
        call.playback.invalidate([call.id])
        #expect(call.playback.chapters.isEmpty && call.playback.state == nil)
    }

    @Test func crossingABoundaryChangesTheCurrentChapterOnce() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let playback = call.playback
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        let changes = Changes()
        Self.watch({ _ = playback.currentChapter }, changes)
        await Self.settle()
        // Not engaged: none.
        #expect(playback.currentChapter == nil && changes.count == 0)
        playback.play()
        #expect(await eventually { playback.currentChapter?.title == "Mornings" })
        await Self.settle()
        #expect(changes.count == 1)
        // Frames come inside SwiftUI updates: the change waits for the next turn.
        for seconds in [0.5, 0.9, 1.01, 1.2, 1.5] { playback.frame(seconds) }
        #expect(playback.currentChapter?.title == "Mornings")
        await Self.settle()
        #expect(playback.currentChapter?.title == "Shipping" && changes.count == 2)
        // The current chapter is the one on the timeline, cut to the 2 s of audio.
        #expect(playback.currentChapter?.endMilliseconds == 2_000)
        for seconds in [1.6, 1.7, 1.9] { playback.frame(seconds) }
        await Self.settle()
        #expect(changes.count == 2)
        // Paused part way keeps it; the end returns to rest and to none.
        call.output.playedFrames = 30_400
        playback.pause()
        call.output.playedFrames = nil
        await Self.settle()
        #expect(playback.currentChapter?.title == "Shipping" && playback.playbackPosition == 1.9)
        playback.play()
        try await Self.playOut(call)
        #expect(await eventually { playback.currentChapter == nil })
    }

    @Test func aSeekStormSetsTheChapterWhereItLands() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let playback = call.playback
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        playback.play()
        #expect(await eventually { playback.currentChapter?.title == "Mornings" })
        await Self.settle()
        let changes = Changes()
        Self.watch({ _ = playback.currentChapter }, changes)
        for seconds in [1.5, 0.2, 1.7, 0.1, 1.2, 0.4, 1.9, 0.3, 1.1] { playback.seek(to: seconds) }
        await Self.settle()
        #expect(playback.currentChapter?.title == "Shipping" && changes.count == 1)
        for seconds in [1.5, 0.2, 1.7, 0.1] { playback.seek(to: seconds) }
        await Self.settle()
        #expect(playback.currentChapter?.title == "Mornings" && changes.count == 2)
        // A seek that is not a number moves nothing.
        playback.seek(to: .nan)
        await Self.settle()
        #expect(playback.currentChapter?.title == "Mornings")
    }

    @Test func choosingAChapterPlaysFromItsStart() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let playback = call.playback
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        playback.playChapter(Self.chapters[1])
        #expect(playback.isPlaying && playback.playbackPosition == 1)
        #expect(await eventually { playback.currentChapter?.title == "Shipping" })
        // A chapter past the audio that is left is not on the timeline, so it does not play.
        playback.playChapter(Self.chapters[2])
        #expect(playback.playbackPosition == 1)
        // Chapters that arrive while it plays put it in its chapter.
        let later = [
            MeetingChapter(startMilliseconds: 0, endMilliseconds: 500, title: "Hello", source: .firstWords),
            MeetingChapter(startMilliseconds: 500, endMilliseconds: 2_000, title: "We ship", source: .firstWords),
        ]
        playback.setChapters(later, marks: [], owner: owner)
        #expect(await eventually { playback.currentChapter?.title == "We ship" })
        #expect(playback.state?.segments.allSatisfy(\.isSpoken) == true)
    }

    // MARK: Chapters, attacks (audit of 2026-12-20)

    /// New chapters in the middle of a seek storm: the chapter is the one where the last seek landed, on the last
    /// chapters, set at most once a turn.
    @Test func newChaptersInASeekStormEndWhereTheLastSeekLanded() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let playback = call.playback
        let other = [
            MeetingChapter(startMilliseconds: 0, endMilliseconds: 1_600, title: "Hello", source: .firstWords),
            MeetingChapter(startMilliseconds: 1_600, endMilliseconds: 2_000, title: "We ship", source: .firstWords),
        ]
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        playback.play()
        playback.pause()
        #expect(await eventually { playback.currentChapter?.title == "Mornings" })
        var generator = SystemRandomNumberGenerator()
        for round in 0..<20 {
            for step in 0..<10 {
                if step % 3 == 0 {
                    playback.setChapters((round + step) % 2 == 0 ? other : Self.chapters, marks: [], owner: owner)
                }
                playback.seek(to: Double.random(in: 0...2, using: &generator))
            }
            await Self.settle()
            let landed = Int((playback.playbackPosition * 1_000).rounded(.down))
            #expect(playback.currentChapter == MeetingChapters.chapter(at: landed, in: playback.shownChapters))
        }
    }

    /// Redact while a topic chapter plays: the summary is erased, and no title from it stays.
    @Test func redactWhileAChapterPlaysLeavesNoTitleOfTheErasedSummary() async throws {
        let (call, segments) = try await Self.summarized()
        defer { call.close() }
        let playback = call.playback
        try await Self.save([("Mornings", segments[0]), ("Shipping", segments[1]), ("Hiring", segments[2])], in: call)
        #expect(await eventually { playback.shownChapters.count == 3 })
        playback.seek(to: 45)
        playback.play()
        #expect(await eventually { playback.currentChapter?.title == "Shipping" })
        try await call.temporary.store.redactMeetingSegment(meetingID: call.id, segmentID: segments[1])
        #expect(await eventually { call.page.summaryRecord == nil && playback.currentChapter == nil })
        await call.page.refresh()
        await Self.settle()
        #expect(playback.currentChapter == nil && playback.shownChapters.isEmpty)
    }

    /// Closing the window suspends the player: its chapter goes, and the page's chapters do not come back until it
    /// resumes.
    @Test func aSuspendedPlayerHasNoChapterAndTakesNone() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let playback = call.playback
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        playback.play()
        #expect(await eventually { playback.currentChapter?.title == "Mornings" })
        playback.suspend()
        await Self.settle()
        #expect(playback.currentChapter == nil && playback.chapters.isEmpty)
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        await Self.settle()
        #expect(playback.chapters.isEmpty && playback.currentChapter == nil)
    }

    /// At the end of the audio, choosing the first chapter plays from 0:00.
    @Test func theFirstChapterAfterTheEndPlaysFromTheStart() async throws {
        let call = try await Self.calls()
        defer { call.close() }
        let owner = try await Self.own(call)
        let playback = call.playback
        playback.setChapters(Self.chapters, marks: [], owner: owner)
        playback.play()
        try await Self.playOut(call)
        #expect(await eventually { !playback.isPlaying && playback.currentChapter == nil })
        let first = try #require(playback.shownChapters.first)
        playback.playChapter(first)
        #expect(playback.isPlaying && playback.playbackPosition == 0)
        #expect(await eventually { playback.currentChapter?.title == "Mornings" })
    }

    /// Only a finished meeting whose audio is kept, with a player, keeps the strip's room; every other page has no
    /// band above its header.
    @Test func onlyAMeetingThatCanPlayKeepsTheStripsRoom() {
        func input(_ phase: MeetingPhase, audioKept: Bool = true) -> MeetingViewInput {
            MeetingViewInput(
                id: "m", title: nil, startedAt: Date(), durationMilliseconds: 600_000,
                language: .init(id: "en", name: "English"), phase: phase, segments: [], audioKept: audioKept)
        }
        #expect(MeetingChapterMapping.canShowChapters(input(.done), hasPlayer: true))
        #expect(!MeetingChapterMapping.canShowChapters(input(.done), hasPlayer: false))
        #expect(!MeetingChapterMapping.canShowChapters(input(.done, audioKept: false), hasPlayer: true))
        for phase in [MeetingPhase.recording, .paused, .writing, .failed(stoppedMilliseconds: 1_000)] {
            #expect(!MeetingChapterMapping.canShowChapters(input(phase), hasPlayer: true))
        }
        #expect(!MeetingChapterMapping.canShowChapters(nil, hasPlayer: true))
    }

    /// A topic with no visible heading makes no chapter, so the eval does not count it as covering the meeting.
    @Test func theEvalsCoverageSkipsHeadingsThatDrawNothing() {
        let record = MeetingSummaryRecord(
            id: "v", meetingID: "m", createdAt: Date(), template: "general", modelID: "model", milliseconds: 1,
            droppedLines: 0, isStale: false, isTouched: false,
            lines: [
                Self.line(.topic, heading: "Budget", [Self.citation(0)]),
                Self.line(.topic, heading: " ", [Self.citation(300_000)]),
                Self.line(.topic, heading: "\u{3164}", [Self.citation(400_000)]),
                Self.line(.topic, heading: "Launch", [Self.citation(500_000)]),
            ])
        let coverage = MeetingSummaryEvalTests.coverage(record, milliseconds: 600_000)
        #expect(coverage.chapters == 2 && coverage.longest == 500_000)
    }

    /// Stopped and started again, the page reads its summary again: one written meanwhile never shows first words.
    @Test func aPageStartedAgainReadsTheSummaryBeforeFirstWords() async throws {
        let call = try await Recorded(final: Self.turning, seconds: 310, summaries: true)
        defer { call.close() }
        let playback = call.playback
        #expect(await eventually { playback.shownChapters.count == 3 })
        call.page.stop()
        let segments = try await Self.segmentIDs(call.temporary.store, call.id)
        try await Self.save([("Budget", segments[0]), ("Launch", segments[2])], in: call)
        let seen = Seen()
        Self.record(playback, into: seen)
        call.page.start()
        #expect(await eventually { playback.shownChapters.map(\.title) == ["Budget", "Launch"] })
        await Self.settle()
        #expect(!seen.sources.contains { $0.contains(.firstWords) })
    }

    // MARK: Chapters from the summary

    private static func citation(_ startMs: Int, available: Bool = true) -> TranscriptCitation {
        TranscriptCitation(
            blockID: "b\(startMs)", track: .me, startMs: startMs, endMs: startMs + 1_000,
            segmentIDs: available ? ["s\(startMs)"] : [], quote: nil, speakerID: nil)
    }

    private static func line(
        _ kind: MeetingSummaryLineKind, heading: String? = nil, status: ActionItemStatus? = nil,
        _ citations: [TranscriptCitation]
    ) -> MeetingSummaryLine {
        MeetingSummaryLine(
            id: UUID().uuidString, kind: kind, heading: heading, text: "Words", owner: nil, duePhrase: nil,
            dueDay: nil, status: status, taint: .firstParty, isTouched: false, isReworded: false,
            citations: citations)
    }

    @Test func topicsGivePointsAndThePersonsItemsGiveTicks() {
        let record = MeetingSummaryRecord(
            id: "v", meetingID: "m", createdAt: Date(), template: "general", modelID: "model", milliseconds: 1,
            droppedLines: 0, isStale: false, isTouched: false,
            lines: [
                Self.line(.overview, [Self.citation(1_000)]),
                // The earliest available citation; an unavailable one before it does not count.
                Self.line(
                    .topic, heading: "Thermal", [Self.citation(90_000), Self.citation(10_000, available: false)]),
                Self.line(.topic, heading: "Budget", [Self.citation(200_000, available: false)]),
                Self.line(.topic, heading: nil, [Self.citation(300_000)]),
                Self.line(.topic, heading: "Hiring", [Self.citation(400_000), Self.citation(350_000)]),
                Self.line(.decision, [Self.citation(120_000)]),
                Self.line(.action, status: .suggested, [Self.citation(130_000)]),
                Self.line(.action, status: .dismissed, [Self.citation(140_000)]),
                Self.line(.action, status: .open, [Self.citation(150_000)]),
                Self.line(.action, status: .waiting, [Self.citation(160_000)]),
                Self.line(.action, status: .done, [Self.citation(170_000)]),
                Self.line(.decision, [Self.citation(180_000, available: false)]),
            ])
        #expect(
            MeetingChapterMapping.points(record) == [
                .init(milliseconds: 90_000, title: "Thermal"), .init(milliseconds: 300_000, title: ""),
                .init(milliseconds: 350_000, title: "Hiring"),
            ])
        #expect(MeetingChapterMapping.marks(record).map(\.time) == [120, 150, 160, 170])
        #expect(MeetingChapterMapping.marks(record).map(\.kind) == [.decision, .actionItem, .actionItem, .actionItem])
        let made = MeetingChapterMapping.make(record, durationMilliseconds: 600_000)
        #expect(made.chapters.map(\.title) == ["Start", "Thermal", "Hiring"])
        #expect(MeetingChapterMapping.points(nil).isEmpty && MeetingChapterMapping.marks(nil).isEmpty)
    }

    /// A 90 s call with three lines, at 0, 30 and 60 s, whose page reads summaries.
    private static func summarized() async throws -> (call: Recorded, segments: [String]) {
        let call = try await Recorded(
            final: [
                Self.final(0, 4_000, "Good morning to you all"), Self.final(30_000, 34_000, "We ship on Monday"),
                Self.final(60_000, 64_000, "Jon starts in March"),
            ], seconds: 90, summaries: true)
        let snapshot = try #require(try await call.temporary.store.meetingPlaybackSnapshot(id: call.id))
        return (call, snapshot.segments.sorted { $0.startMs < $1.startMs }.map(\.id))
    }

    @discardableResult private static func save(
        _ topics: [(heading: String, segment: String)], extra: [MeetingSummaryLineDraft] = [], in call: Recorded
    ) async throws -> String? {
        try await save(topics, extra: extra, store: call.temporary.store, id: call.id)
    }

    @discardableResult private static func save(
        _ topics: [(heading: String, segment: String)], extra: [MeetingSummaryLineDraft] = [], store: LocalStore,
        id: String
    ) async throws -> String? {
        let input = try #require(try await store.meetingSummaryInput(id: id))
        let lines =
            topics.map {
                MeetingSummaryLineDraft(kind: .topic, heading: $0.heading, text: "About it", segmentIDs: [$0.segment])
            } + extra
        return try await store.saveMeetingSummary(
            MeetingSummaryDraft(template: "general", modelID: "model", milliseconds: 1, droppedLines: 0, lines: lines),
            for: input, at: Date())
    }

    @Test func theSummarysTopicsAreTheChaptersAndFollowItsChanges() async throws {
        let (call, segments) = try await Self.summarized()
        defer { call.close() }
        let playback = call.playback
        #expect(playback.chapters.isEmpty)
        try await Self.save(
            [("Mornings", segments[0]), ("Shipping", segments[1]), ("Hiring", segments[2])],
            extra: [MeetingSummaryLineDraft(kind: .decision, text: "Ship", segmentIDs: [segments[1]])], in: call)
        #expect(await eventually { playback.shownChapters.map(\.title) == ["Mornings", "Shipping", "Hiring"] })
        #expect(playback.state?.segments.map(\.start) == [0, 30, 60])
        #expect(playback.state?.marks == [PlayerMark(time: 30, kind: .decision)])
        // A summary written while it plays puts the player in its chapter.
        playback.seek(to: 45)
        playback.play()
        let again = try #require(
            try await Self.save([("Hello", segments[0]), ("Launch", segments[1])], in: call))
        #expect(await eventually { playback.currentChapter?.title == "Launch" })
        #expect(playback.shownChapters.map(\.title) == ["Hello", "Launch"])
        // Undo of Summarize Again brings the earlier chapters back.
        _ = try await call.temporary.store.undoChangeSet(id: again, at: Date())
        #expect(await eventually { playback.currentChapter?.title == "Shipping" })
        #expect(playback.shownChapters.map(\.title) == ["Mornings", "Shipping", "Hiring"])
        // Redact erases the summary, and its chapters with it.
        try await call.temporary.store.redactMeetingSegment(meetingID: call.id, segmentID: segments[2])
        #expect(await eventually { playback.chapters.isEmpty && call.page.summaryRecord == nil })
        #expect(playback.shownChapters.isEmpty && playback.state?.segments.isEmpty != false)
    }

    @Test func tryAgainAfterALoadFailureBringsTheChaptersBack() async throws {
        let (call, segments) = try await Self.summarized()
        defer { call.close() }
        let playback = call.playback
        try await Self.save([("Mornings", segments[0]), ("Shipping", segments[1])], in: call)
        #expect(await eventually { playback.shownChapters.count == 2 })
        call.output.fails = true
        playback.play()
        #expect(await eventually { playback.unavailable })
        #expect(playback.shownChapters.isEmpty && playback.state == nil)
        call.output.fails = false
        playback.retry()
        // The page's column reads again on the player's refresh revision.
        await call.page.refresh()
        #expect(await eventually { playback.ready && playback.shownChapters.count == 2 })
    }

    @Test func aPageThatNoLongerOwnsThePlayerDoesNotSetItsChapters() async throws {
        let (call, segments) = try await Self.summarized()
        defer { call.close() }
        try await Self.save([("Mornings", segments[0]), ("Shipping", segments[1])], in: call)
        #expect(await eventually { call.playback.shownChapters.count == 2 })
        // A second page takes the player; it reads no summary, so it has no chapters.
        var context = MeetingPageContext(
            store: call.temporary.store, coordinator: nil, languageSupport: { _ in .live },
            echoModel: { .notDownloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
        context.playback = call.playback
        let other = MeetingPageModel(id: call.id, context: context)
        defer { other.stop() }
        other.start()
        await other.refresh()
        #expect(await eventually { call.playback.ready })
        #expect(call.playback.chapters.isEmpty)
        // The first page still reads and applies, and its chapters stay off the player.
        await call.page.refresh()
        #expect(call.playback.chapters.isEmpty && call.playback.shownChapters.isEmpty)
    }

    // MARK: Chapters from the transcript

    /// A 310 s call of three lines, each after 10 s of silence on both sides, so the first words said give three
    /// chapters (D9).
    private static let turning = [
        Self.final(0, 95_000, "Let us go over the budget for the new quarter"),
        Self.final(105_000, 200_000, "Next we should talk about the spring hiring plan"),
        Self.final(210_000, 305_000, "Last comes the launch date and the rollout"),
    ]

    private static func segmentIDs(_ store: LocalStore, _ id: String) async throws -> [String] {
        let snapshot = try #require(try await store.meetingPlaybackSnapshot(id: id))
        return snapshot.segments.sorted { $0.startMs < $1.startMs }.map(\.id)
    }

    @MainActor private final class Seen { var sources: [[MeetingChapter.Source]] = [] }

    /// Keeps each value the player's chapters take.
    private static func record(_ playback: MeetingPlaybackController, into seen: Seen) {
        withObservationTracking {
            _ = playback.chapters
        } onChange: {
            Task { @MainActor in
                seen.sources.append(playback.chapters.map(\.source))
                record(playback, into: seen)
            }
        }
    }

    @Test func theFirstWordsComeOnlyWhenTheTopicsGiveNoneAndTheTurnsAreThere() {
        let turns = Self.turning.map {
            MeetingChapters.Turn(
                startMilliseconds: $0.startMilliseconds, endMilliseconds: $0.endMilliseconds, speaker: "me",
                text: $0.text)
        }
        func record(_ lines: [MeetingSummaryLine]) -> MeetingSummaryRecord {
            MeetingSummaryRecord(
                id: "v", meetingID: "m", createdAt: Date(), template: "general", modelID: "model", milliseconds: 1,
                droppedLines: 0, isStale: false, isTouched: false, lines: lines)
        }
        let decision = Self.line(.decision, [Self.citation(150_000)])
        let one = record([Self.line(.topic, heading: "Budget", [Self.citation(100_000)]), decision])
        let two = record([
            Self.line(.topic, heading: "Budget", [Self.citation(0)]),
            Self.line(.topic, heading: "Launch", [Self.citation(200_000)]),
        ])
        // Not read yet, or not finished: no turns, so nothing.
        #expect(MeetingChapterMapping.make(nil, durationMilliseconds: 310_000).chapters.isEmpty)
        // No summary, or one topic: the first words, with the summary's ticks kept.
        #expect(MeetingChapterMapping.make(nil, turns: turns, durationMilliseconds: 310_000).chapters.count == 3)
        let fallback = MeetingChapterMapping.make(one, turns: turns, durationMilliseconds: 310_000)
        #expect(fallback.chapters.map(\.source) == [.firstWords, .firstWords, .firstWords])
        #expect(fallback.marks == [PlayerMark(time: 150, kind: .decision)])
        // Two topics win over the turns.
        let topics = MeetingChapterMapping.make(two, turns: turns, durationMilliseconds: 310_000)
        #expect(topics.chapters.map(\.title) == ["Budget", "Launch"])
        // Under 5 minutes there is no fallback.
        #expect(MeetingChapterMapping.make(nil, turns: turns, durationMilliseconds: 299_999).chapters.isEmpty)
    }

    @Test func withoutTopicsTheFirstWordsAreTheChaptersUntilASummaryHasThem() async throws {
        let call = try await Recorded(final: Self.turning, seconds: 310, summaries: true)
        defer { call.close() }
        let playback = call.playback
        let spoken = [MeetingChapter.Source](repeating: .firstWords, count: 3)
        #expect(await eventually { playback.shownChapters.map(\.source) == spoken })
        #expect(playback.shownChapters.map(\.startMilliseconds) == [0, 105_000, 210_000])
        #expect(playback.shownChapters.first?.title.hasPrefix("Let us go over the budget") == true)
        #expect(playback.state?.segments.map(\.isSpoken) == [true, true, true])
        // A summary with topics replaces them.
        let segments = try await Self.segmentIDs(call.temporary.store, call.id)
        try await Self.save([("Budget", segments[0]), ("Hiring", segments[1]), ("Launch", segments[2])], in: call)
        #expect(await eventually { playback.shownChapters.map(\.title) == ["Budget", "Hiring", "Launch"] })
        #expect(playback.shownChapters.allSatisfy { $0.source == .topic })
        #expect(playback.state?.segments.map(\.isSpoken) == [false, false, false])
        // One topic gives no topic chapters, so the first words come back.
        try await Self.save([("Budget", segments[1])], in: call)
        #expect(await eventually { playback.shownChapters.map(\.source) == spoken })
    }

    @Test func openingAMeetingThatHasASummaryNeverShowsFirstWords() async throws {
        let seen = Seen()
        let call = try await Recorded(final: Self.turning, seconds: 310, summaries: true) { store, id, playback in
            let segments = try await Self.segmentIDs(store, id)
            try await Self.save([("Budget", segments[0]), ("Launch", segments[2])], store: store, id: id)
            Self.record(playback, into: seen)
        }
        defer { call.close() }
        #expect(await eventually { call.playback.shownChapters.map(\.title) == ["Budget", "Launch"] })
        await Self.settle()
        #expect(!seen.sources.isEmpty)
        #expect(!seen.sources.contains { $0.contains(.firstWords) })
    }

    @Test func withoutSummariesTheFirstWordsComeAtOnce() async throws {
        let call = try await Recorded(final: Self.turning, seconds: 310)
        defer { call.close() }
        #expect(await eventually { call.playback.shownChapters.count == 3 })
        #expect(call.playback.shownChapters.allSatisfy { $0.source == .firstWords })
    }

    @Test func aShortCallHasNoFirstWordsChapters() async throws {
        // 90 s, under the 5 minutes D9 needs, with no summary.
        let (call, _) = try await Self.summarized()
        defer { call.close() }
        await call.page.refresh()
        await Self.settle()
        #expect(call.playback.chapters.isEmpty)
    }

    // MARK: The page

    private static func input(_ count: Int) -> MeetingViewInput {
        MeetingViewInput(
            id: "m", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_652_120),
            durationMilliseconds: count * 2_000, language: .init(id: "en", name: "English"), phase: .done,
            segments: (0..<count).map { index in
                MeetingSegmentInput(
                    id: "s\(index)", speaker: index.isMultiple(of: 2) ? .me : .others,
                    startMilliseconds: index * 2_000, endMilliseconds: index * 2_000 + 1_800,
                    text: "Segment \(index) with a few more words to wrap", isFinal: true)
            })
    }

    /// The library window on a meeting with a fixed player, in front.
    private static func window(_ input: MeetingViewInput, _ playback: MeetingPlaybackController) -> NSWindow {
        var state = LibraryFixtures.shipped(.section(.meetings))
        state.path = [.item(.meeting, input.id)]
        let window = LibraryFixtures.window(
            state,
            ownerView: LibraryOwnerViews.fixed(
                DictationsFixtures.state(.list), meeting: .make(input), playback: playback))
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        return window
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private static func press(_ code: UInt16, _ characters: String, in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: code == 49 ? [] : [.function], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
    }

    /// The player's own frames reach the rows.
    @Test func theShownRowsDarkenAsThePlayerMoves() async throws {
        let input = Self.input(6)
        let playback = MeetingPlaybackController.fixture(input, at: 5)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: MeetingItemColumn(state: .make(input), actions: MeetingViewActions(), playback: playback))
        window.contentView?.layoutSubtreeIfNeeded()
        func bounds() -> [Bool] {
            Self.all(ReadingTextView.self, in: window.contentView).sorted { $0.string < $1.string }
                .map { $0.appliedBound == ($0.string as NSString).length }
        }
        // Segment 2 runs from 4 s to 5.8 s.
        #expect(await eventually { bounds() == [true, true, true, false, false, false] })
        playback.seek(to: 9)
        #expect(await eventually { bounds() == [true, true, true, true, true, false] })
    }

    /// A long meeting with its player still builds only the rows near the visible ones, and quickly.
    @Test func aLongMeetingWithAPlayerBuildsOnlyVisibleRows() async throws {
        let input = Self.input(3_000)
        let window = Self.window(input, .fixture(input))
        defer { window.close() }
        let started = ContinuousClock.now
        window.makeKeyAndOrderFront(nil)
        #expect(await eventually { !Self.all(ReadingTextView.self, in: window.contentView).isEmpty })
        let elapsed = ContinuousClock.now - started
        #expect(elapsed <= timingBudget(.milliseconds(500)), "first rows after \(elapsed)")
        try await Task.sleep(for: .milliseconds(200))
        let count = Self.all(ReadingTextView.self, in: window.contentView).count
        #expect(count < 200, "built \(count) of 3,000 rows")
    }

    /// The page has the focus when it opens, and its keys play and stop following; the title keeps its own.
    @Test func thePagesKeysPlayAndStopFollowingAndTheTitleKeepsItsOwn() async throws {
        let input = Self.input(200)
        let playback = MeetingPlaybackController.fixture(input, at: 3)
        let window = Self.window(input, playback)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        try #require(NSApp.keyWindow === window)
        #expect(!(window.firstResponder is NSText))
        #expect(playback.reader.isFollowing)
        let scroll = try #require(
            Self.all(ReadingTextView.self, in: window.contentView).first?.enclosingScrollView)
        let before = scroll.contentView.bounds.minY
        try Self.press(121, String(try #require(UnicodeScalar(NSPageDownFunctionKey))), in: window)
        #expect(await eventually { scroll.contentView.bounds.minY > before + 100 })
        #expect(await eventually { !playback.reader.isFollowing })
        // The fixture has no audio, so Space can only pause it.
        try Self.press(49, " ", in: window)
        #expect(await eventually { !playback.isPlaying })

        let edited = MeetingPlaybackController.fixture(input, at: 3)
        let second = Self.window(input, edited)
        defer { second.close() }
        second.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        let title = try #require(
            Self.all(NSTextField.self, in: second.contentView).first { $0.stringValue == "Weekly sync" })
        #expect(second.makeFirstResponder(title))
        title.currentEditor()?.selectedRange = NSRange(location: 6, length: 0)
        try Self.press(49, " ", in: second)
        #expect(await eventually { title.currentEditor()?.string == "Weekly  sync" })
        #expect(edited.isPlaying)
    }

    @Test func aClickOnATimePlaysFromItsLine() async throws {
        let input = Self.input(6)
        let playback = MeetingPlaybackController.fixture(input)
        let window = Self.window(input, playback)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        func line() -> ReadingTextView? {
            Self.all(ReadingTextView.self, in: window.contentView).first { $0.string.hasPrefix("Segment 2 ") }
        }
        #expect(await eventually { line() != nil })
        try await Task.sleep(for: .milliseconds(300))
        // The time stands left of the speaker and the words.
        let gutters = HaloTokens.Layout.transcriptTimestampGutter + HaloTokens.Layout.transcriptSpeakerGutter
        let point = try #require(line()).convert(NSPoint(x: 10 - gutters, y: 10), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        #expect(await eventually { playback.playbackPosition == 4 })
    }

    /// Jump to Playing stands in the player's row: the player keeps its height, so the page does not move.
    /// `MeetingReplayReaderTests` has the button itself.
    @Test(arguments: [700.0, 420]) func jumpToPlayingDoesNotChangeThePlayersHeight(_ width: CGFloat) async throws {
        let input = Self.input(200)
        let playback = MeetingPlaybackController.fixture(input, at: 5)
        let host = NSHostingView(rootView: MeetingReplayBar(playback: playback).frame(width: width))
        // The first picture draws the waveform, which then settles.
        _ = host.snapshot()
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let before = host.fittingSize
        let image = try #require(host.snapshot())
        playback.reader.showsTranscript = true
        playback.reader.userScrolled()
        try #require(playback.reader.canJump)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize == before)
        #expect(try #require(host.snapshot()) != image, "the button is in the player")
        playback.reader.jumpToPlaying()
        try await Task.sleep(for: .milliseconds(100))
        #expect(try #require(host.snapshot()) == image, "and nothing else changed")
    }

    /// Controls, Jump to Playing, with a dictation shown: its detail takes the command before the window can.
    @Test func jumpToPlayingInTheMenuReachesAShownDictation() async throws {
        let window = DictationsFixtures.window(.playerLong)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        #expect(await eventually { !Self.all(DictationDetailScrollView.self, in: window.contentView).isEmpty })
        let detail = try #require(Self.all(DictationDetailScrollView.self, in: window.contentView).first)
        try #require(await eventually { NSApp.keyWindow === window })
        #expect(window.makeFirstResponder(detail.textView))
        let target = NSApp.target(forAction: #selector(MainWindowController.jumpToPlaying(_:)), to: nil, from: nil)
        #expect(target as? NSView === detail)
    }

    /// Controls, Jump to Playing: for a meeting it is the window's, on at the same moments as the page's own button.
    @Test func jumpToPlayingInTheMenuFollowsTheMeeting() async throws {
        let call = try await Recorded(final: [Self.final(0, 800, "Good morning")])
        defer { call.close() }
        let model = LibraryWindowModel(store: call.temporary.store, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        var context = MeetingPageContext(
            store: call.temporary.store, coordinator: nil, languageSupport: { _ in .live },
            echoModel: { .notDownloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
        context.playback = call.playback
        model.meetingPages = context
        model.state.path = [.item(.meeting, call.id)]
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        controller.show()
        try #require(await eventually { NSApp.keyWindow === controller.window && call.playback.ready })
        let item = NSMenuItem(
            title: "Jump to Playing", action: #selector(MainWindowController.jumpToPlaying(_:)), keyEquivalent: "")
        // The menu's item names the dictation detail's method; the window answers to the same one.
        #expect(item.action == #selector(DictationDetailScrollView.jumpToPlaying(_:)))
        let reader = call.playback.reader
        #expect(!controller.validateMenuItem(item))
        call.playback.play()
        // The page says so itself: without a summary it shows the transcript.
        #expect(await eventually { reader.showsTranscript })
        #expect(!controller.validateMenuItem(item))
        reader.userScrolled()
        #expect(controller.validateMenuItem(item))
        controller.jumpToPlaying(nil)
        #expect(reader.isFollowing && !controller.validateMenuItem(item))
    }
}

extension NSView {
    fileprivate func snapshot() -> Data? {
        frame.size = fittingSize
        layoutSubtreeIfNeeded()
        guard let image = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: image)
        return image.tiffRepresentation
    }
}
