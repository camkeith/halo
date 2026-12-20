import AVFoundation
import AppKit
import HaloCore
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
        func setVolume(_ volume: Float, for track: MeetingTrack) {}
        func schedule(
            me: AVAudioPCMBuffer, others: AVAudioPCMBuffer,
            finished: @escaping @MainActor @Sendable (MeetingTrack) -> Void
        ) throws {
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

        @MainActor init(final: [LiveTranscriptSegment], live: [MeetingTrack: [MeetingSegmentDraft]] = [:])
            async throws
        {
            temporary = try await TemporaryStore()
            let store = temporary.store
            let created = Date()
            id = try await store.createMeeting(
                createdAt: created, title: "Recorded call", sourceApp: nil, inPerson: false, language: "en",
                calendarSeriesKey: nil, occurrenceDate: nil)
            for track in MeetingTrack.allCases {
                try await store.beginMeetingJournal(
                    id: id, track: track, startOffsetMs: 0, createdAt: created, audioExpiresAt: nil)
                for _ in 0..<2 {
                    try await store.appendMeetingAudio(
                        id: id, track: track, samples: Array(repeating: 0.5, count: SpeechAudioFormat.sampleRate))
                }
                try await store.finishMeetingJournal(id: id, track: track)
            }
            for (track, segments) in live {
                try await store.insertLiveSegments(meetingID: id, track: track, segments: segments, onSpeakers: false)
            }
            try await store.setMeetingState(
                id: id, .processing, endedAt: created, durationMs: 2_000, autoStopReason: nil)
            try await Self.commit(final, id: id, store: store)
            playback = MeetingPlaybackController(
                queue: MeetingPlaybackQueue(output: output), defaults: LibraryTestStore.defaults())
            var context = MeetingPageContext(
                store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
                downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
            context.playback = playback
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
        try #require(await eventually { !call.output.finish.isEmpty })
        for finish in call.output.finish { for track in MeetingTrack.allCases { finish(track) } }
        #expect(await eventually { !reader.isPlaying })
        #expect(view.appliedBound == -1)
    }

    /// Playback follows the lines the page shows: no live line that a final one replaced, and none past the audio.
    @Test func theReaderHasTheShownLinesThatTheAudioReaches() async throws {
        let call = try await Recorded(
            final: [Self.final(0, 800, "Good morning"), Self.final(2_000, 2_600, "Past the end")],
            live: [
                .me: [MeetingSegmentDraft(startMs: 0, endMs: 700, text: "Good mourning")],
                .others: [MeetingSegmentDraft(startMs: 900, endMs: 1_500, text: "Hello")],
            ])
        defer { call.close() }
        let input = try #require(call.page.input)
        #expect(Set(input.shownSegments.map(\.text)) == ["Good morning", "Hello", "Past the end"])
        for segment in input.segments {
            let isShown = input.shownSegments.contains(segment) && segment.startMilliseconds < 2_000
            #expect((call.playback.reader.line(segment.id) != nil) == isShown)
        }
    }

    /// A new final transcript can hear other words at the same times; its lines have other ids.
    @Test func aNewTranscriptReplacesTheLinesAndInvalidationEmptiesThem() async throws {
        let call = try await Recorded(final: [Self.final(0, 800, "Good morning")])
        defer { call.close() }
        let reader = call.playback.reader
        let old = try #require(call.shown.first)
        #expect(reader.line(old) != nil)
        try await Recorded.commit([Self.final(0, 800, "Good mourning")], id: call.id, store: call.temporary.store)
        await call.page.refresh()
        let new = try #require(call.shown.first)
        #expect(new != old)
        #expect(reader.line(old) == nil && reader.line(new) != nil)
        call.playback.invalidate([call.id])
        #expect(reader.line(new) == nil && !reader.isAvailable)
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
    @Test(arguments: [700.0, 420]) func jumpToPlayingDoesNotChangeThePlayersHeight(_ width: CGFloat) async throws {
        let input = Self.input(200)
        let playback = MeetingPlaybackController.fixture(input, at: 5)
        let host = NSHostingView(rootView: MeetingReplayBar(playback: playback).frame(width: width))
        host.layoutSubtreeIfNeeded()
        let before = host.fittingSize
        playback.reader.showsTranscript = true
        playback.reader.userScrolled()
        try #require(playback.reader.canJump)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize == before)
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
