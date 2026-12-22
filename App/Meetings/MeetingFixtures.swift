#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloUI
    import SwiftUI

    /// Fixed meeting windows for `make snapshots` (add-meeting-capture tasks 11.1 and 11.2): each meeting page comes
    /// from fixed `MeetingViewInput` values passed through `MeetingViewState.make`, and each first-use state is a fixed
    /// `MeetingAudioStepState`, with no store, no coordinator and no-op actions. The conversation is invented sample
    /// prose, never user data.
    @MainActor enum MeetingFixtures {
        enum Page {
            case recording, paused, empty, final, mySideOnly, writing, writingLong, failed, languageNote
            case echoNote
            /// The call's people told apart (add-meeting-speakers task 1.14): Speaker 1, Jon and Me.
            case speakers
            /// In person, the room told apart, one name long enough to be cut.
            case speakersInRoom
            /// The same call with Jon linked to People, and with a third voice joined into his (slice 2).
            case speakersLinked, speakersJoined
        }

        enum Step {
            case consent, notRequested, waiting, granted, skipped, calendar, models
        }

        /// The main window on Meetings with the page pushed, as the library opens a meeting (D16).
        static func window(_ page: Page, dialog: MeetingViewDialog? = nil) -> NSWindow {
            var state = LibraryFixtures.shipped(.section(.meetings))
            state.path = [.item(.meeting, input(page).id)]
            return LibraryFixtures.window(
                state,
                ownerView: LibraryOwnerViews.fixed(
                    DictationsFixtures.state(.list), meeting: MeetingViewState.make(input(page)), dialog: dialog))
        }

        /// The person menu of a speaker in the room, with a name typed that nobody in People has. A popover over a
        /// sheet cannot be captured, so it stands in a window of its own.
        static func people() -> NSWindow {
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Speakers"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: MeetingPersonPicker(
                    row: .init(
                        id: "b", placeholder: "Speaker 2", name: "", timeSpoken: "4 minutes", longestLineID: nil,
                        offersMe: true),
                    typed: "Jon",
                    people: [
                        .init(id: "1", name: "Jon Park", hint: "Works at Northwind"),
                        .init(id: "2", name: "Jon Rivera"),
                    ]
                ).background(HaloTokens.Color.surface.color, ignoresSafeAreaEdges: .all))
            return window
        }

        /// A finished meeting with its player (add-meeting-replay task 1.10).
        enum Replay {
            /// Never played: the page reads as it does without a player.
            case ready
            case playing
            /// The person scrolled back to the top while a later line plays.
            case jump, jumpNarrow
            case narrow
            /// Both sides speak at once, each line part way through its words.
            case words, wordsContrast, wordsCited
            /// Six chapters from the summary, two decisions and one action item, playing in the fourth chapter with
            /// its title above the transcript; pointing at the second chapter; the Chapters list open
            /// (add-meeting-replay task 3.7).
            case chapters, chaptersHover, chaptersList
            /// No summary: chapters from the first words said at each turn, in SF Pro (task 4.3).
            case chaptersSpoken

            var showsWords: Bool { self == .words || self == .wordsContrast || self == .wordsCited }
            var showsChapters: Bool {
                self == .chapters || self == .chaptersHover || self == .chaptersList || self == .chaptersSpoken
            }
        }

        /// A summary's six topics over the 6 minute call, in New York.
        private static let topicChapters: [MeetingChapter] = {
            let starts = [0, 71, 120, 175, 240, 300]
            let titles = [
                "Export readiness", "Progress label copy", "Shipping on Thursday", "Support help page",
                "Rollout at ten percent for the first day", "Next steps",
            ]
            return starts.indices.map { index in
                MeetingChapter(
                    startMilliseconds: starts[index] * 1_000,
                    endMilliseconds: (index + 1 < starts.count ? starts[index + 1] : 360) * 1_000,
                    title: titles[index], source: .topic)
            }
        }()

        /// Two decisions and one action item the person added.
        private static let chapterMarks = [
            PlayerMark(time: 44, kind: .decision), PlayerMark(time: 148, kind: .actionItem),
            PlayerMark(time: 251, kind: .decision),
        ]

        static func replay(_ replay: Replay) -> NSWindow {
            let long = replay == .jump || replay == .jumpNarrow || replay.showsChapters
            var segments = segments(final: true, repeats: long ? 4 : 1)
            if replay.showsWords { segments[4].endMilliseconds = segments[5].endMilliseconds }
            let input = make(
                phase: .done, duration: long ? 360_000 : 90_000, segments: segments, gaps: [dictation])
            let playback: MeetingPlaybackController =
                switch replay {
                case .words, .wordsContrast, .wordsCited:
                    .fixture(input, at: 47, highlight: spokenEvenly(segments))
                case .ready: .fixture(input)
                case .playing, .narrow: .fixture(input, at: 47)
                case .jump, .jumpNarrow: .fixture(input, at: 317, isScrolledAway: true)
                case .chapters, .chaptersHover, .chaptersList:
                    .fixture(input, at: 200, chapters: topicChapters, marks: chapterMarks)
                case .chaptersSpoken:
                    // The page's own fallback over the sample lines: turns at 2:06 and 4:11.
                    .fixture(
                        input, at: 200,
                        chapters: MeetingChapters.fromTranscript(
                            MeetingChapterMapping.turns(input), durationMilliseconds: input.durationMilliseconds),
                        marks: [])
                }
            var state = LibraryFixtures.shipped(.section(.meetings))
            state.path = [.item(.meeting, input.id)]
            // Each window is captured before the next is made, so the override holds for this one only.
            PlayerMotion.contrastOverride = replay == .wordsContrast ? true : nil
            let owners = LibraryOwnerViews.fixed(
                DictationsFixtures.state(.list), meeting: MeetingViewState.make(input),
                cited: replay == .wordsCited ? segments[5].id : nil, playback: playback,
                showsChapters: replay == .chaptersList)
            let window = LibraryFixtures.window(state, ownerView: owners)
            if replay == .chaptersHover {
                Task { @MainActor in
                    // The player sits inside SwiftUI: point at the second chapter once the window has laid it out.
                    try? await Task.sleep(for: .milliseconds(600))
                    waveform(in: window.contentView)?.showChapterHover(at: 95)
                }
            }
            if replay == .narrow || replay == .jumpNarrow {
                window.setContentSize(
                    NSSize(width: HaloTokens.Layout.mainWindowWidthMin, height: HaloTokens.Layout.mainWindowHeightMin))
            }
            return window
        }

        private static func waveform(in view: NSView?) -> WaveformView? {
            guard let view else { return nil }
            if let waveform = view as? WaveformView { return waveform }
            return view.subviews.lazy.compactMap { waveform(in: $0) }.first
        }

        /// Every word of a line takes the same time.
        private static func spokenEvenly(
            _ segments: [MeetingSegmentInput]
        ) -> (_ lineID: String, _ seconds: Double) -> ReadingHighlight? {
            { id, seconds in
                guard let line = segments.first(where: { $0.id == id }) else { return nil }
                let words = line.text.split(separator: " ")
                let length = (line.endMilliseconds - line.startMilliseconds) / words.count
                let index = min((Int(seconds * 1_000) - line.startMilliseconds) / length, words.count - 1)
                let word = words[index]
                let range = NSRange(word.startIndex..<word.endIndex, in: line.text)
                return ReadingHighlight(
                    playedUpperBound: NSMaxRange(range), current: range, currentMilliseconds: length)
            }
        }

        static func window(_ step: Step) -> NSWindow {
            MeetingAudioStepWindowController.makeWindow(state: state(step))
        }

        // MARK: Pages

        static func input(_ page: Page) -> MeetingViewInput {
            switch page {
            case .recording:
                return make(phase: .recording, duration: 754_000, segments: segments(final: false), gaps: [dictation])
            case .paused:
                return make(phase: .paused, duration: 754_000, segments: segments(final: false), gaps: [dictation])
            case .empty:
                return make(phase: .recording, duration: 4_000, segments: [])
            case .final:
                return make(phase: .done, duration: 2_530_000, segments: segments(final: true), gaps: [dictation])
            case .mySideOnly:
                var input = make(
                    phase: .done, duration: 2_530_000,
                    segments: segments(final: true).filter { $0.speaker == .me }, gaps: [dictation])
                input.othersCaptured = false
                return input
            case .writing:
                return make(phase: .writing, duration: 2_530_000, segments: segments(final: false), gaps: [paused])
            case .writingLong:
                // An hour of conversation: the final pass shows in the header, above rows that run past the window.
                return make(phase: .writing, duration: 3_600_000, segments: segments(final: false, repeats: 40))
            case .failed:
                // Retention erases a failed meeting's audio 7 days after it ended, and the note names the day (#193).
                var input = make(
                    phase: .failed(stoppedMilliseconds: 1_122_000), duration: 2_530_000,
                    segments: segments(final: false))
                input.audioDeletedOn = input.startedAt.addingTimeInterval(2_530 + 7 * 86_400)
                return input
            case .languageNote:
                var input = make(phase: .writing, duration: 1_806_000, segments: [])
                input.title = "Tokyo office check-in"
                input.language = japanese
                input.languageSupport = .afterMeeting
                return input
            case .echoNote:
                var input = make(phase: .done, duration: 2_530_000, segments: segments(final: true))
                input.echo = .notDownloaded
                return input
            case .speakers:
                // Lines 0 and 4 are one person, 1, 6 and 8 another, whom the owner named.
                let owners = [0: "a", 1: "b", 4: "a", 6: "b", 8: "b"]
                var input = make(
                    phase: .done, duration: 2_530_000,
                    segments: segments(final: true).enumerated().map { index, segment in
                        var segment = segment
                        segment.speakerID = owners[index]
                        return segment
                    }, gaps: [dictation])
                input.speakers = [
                    .init(id: "a", track: .others, ordinal: 1), .init(id: "b", track: .others, ordinal: 2, name: "Jon"),
                ]
                input.speakerModel = .downloaded
                return input
            case .speakersLinked:
                var input = input(.speakers)
                input.speakers[1] = .init(
                    id: "b", track: .others, ordinal: 2, personName: "Jon", personID: "fixture-jon")
                return input
            case .speakersJoined:
                var input = input(.speakers)
                input.segments[8].speakerID = "c"
                input.speakers.append(.init(id: "c", track: .others, ordinal: 3, mergedInto: "b"))
                return input
            case .speakersInRoom:
                let owners = ["x", "x", "y", "y", "z", "y", "x", "y", "z"]
                var input = make(
                    phase: .done, duration: 2_530_000,
                    segments: segments(final: true).enumerated().map { index, segment in
                        var segment = segment
                        segment.speaker = .me
                        segment.speakerID = owners[index]
                        return segment
                    })
                input.inPerson = true
                input.sourceApp = nil
                input.speakers = [
                    .init(id: "x", track: .me, ordinal: 1, name: "Cameron"), .init(id: "y", track: .me, ordinal: 2),
                    .init(id: "z", track: .me, ordinal: 3, name: "Jon from the platform team in Berlin"),
                ]
                input.speakerModel = .downloaded
                return input
            }
        }

        private static func make(
            phase: MeetingPhase, duration: Int, segments: [MeetingSegmentInput], gaps: [MeetingGapInput] = []
        ) -> MeetingViewInput {
            let done = phase == .done
            return MeetingViewInput(
                id: "fixture-meeting", title: "Launch review", startedAt: date(hour: 14, minute: 2),
                endedAt: done ? date(hour: 14, minute: 44) : nil, durationMilliseconds: duration, sourceApp: "Zoom",
                language: english, languages: [english, french, german, japanese], phase: phase,
                segments: segments, gaps: gaps, finalEngine: done ? SpeechEngineID.ultra.displayName : nil,
                finalMilliseconds: done ? 1_400 : nil, timeZone: timeZone)
        }

        private static let lines: [(MeetingSpeaker, Int, String)] = [
            (.others, 3, "Thanks for joining. The goal today is to decide whether the export work ships this week."),
            (.others, 11, "Jon finished the last two fixes on Tuesday, so the build is ready for a final pass."),
            (.me, 19, "I ran it on the old laptop this morning and the large exports finished without a stall."),
            (.me, 27, "One thing I noticed is that the progress label still says preparing after it starts."),
            (.others, 36, "That's a copy change. We can fix it today without touching the export code."),
            (.me, 44, "Good. Then I'm comfortable shipping Thursday if support has the new help page."),
            (.others, 58, "Support has a draft. I'll send it to you after this call so you can check the steps."),
            (.me, 71, "Thanks. Let's keep the rollout to ten percent for the first day and watch the reports."),
            (.others, 83, "Agreed. I'll write that down as the plan and share it with the team this afternoon."),
        ]

        /// The sample lines, `repeats` times over, each pass 90 s after the last.
        private static func segments(final: Bool, repeats: Int = 1) -> [MeetingSegmentInput] {
            (0..<repeats).flatMap { pass in
                lines.enumerated().map { index, line in
                    let next = index + 1 < lines.count ? lines[index + 1].1 : 90
                    return MeetingSegmentInput(
                        id: "\(final ? "final" : "live")-\(pass)-\(index)", speaker: line.0,
                        startMilliseconds: (pass * 90 + line.1) * 1_000,
                        endMilliseconds: (pass * 90 + next) * 1_000, text: line.2, isFinal: final)
                }
            }
        }

        /// The owner dictated into another app for 6 s; the microphone track was muted there.
        private static let dictation = MeetingGapInput(
            speaker: .me, startMilliseconds: 50_000, endMilliseconds: 56_000, reason: .dictation)
        private static let paused = MeetingGapInput(
            speaker: nil, startMilliseconds: 50_000, endMilliseconds: 57_000, reason: .paused)

        private static let english = MeetingLanguageOption(id: "en", name: "English")
        private static let french = MeetingLanguageOption(id: "fr", name: "French")
        private static let german = MeetingLanguageOption(id: "de", name: "German")
        private static let japanese = MeetingLanguageOption(id: "ja", name: "Japanese")

        /// Monday 7 December 2026 in Los Angeles.
        private static let timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt

        private static func date(hour: Int, minute: Int) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let components = DateComponents(year: 2026, month: 12, day: 7, hour: hour, minute: minute)
            return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
        }

        // MARK: First use

        static func state(_ step: Step) -> MeetingAudioStepState {
            switch step {
            case .consent:
                rows(phase: .consent, audio: .notRequested, calendar: .notRequested)
            case .notRequested:
                rows(phase: .rows, audio: .notRequested, calendar: .notRequested)
            case .waiting:
                rows(phase: .rows, audio: .waiting(showsSettings: true), calendar: .notRequested)
            case .granted:
                rows(phase: .rows, audio: .granted, calendar: .notRequested)
            case .skipped:
                rows(phase: .rows, audio: .skipped, calendar: .skipped)
            case .calendar:
                rows(phase: .rows, audio: .granted, calendar: .notGranted)
            case .models:
                // The tallest page: a first use on a Mac without the meeting models (one downloading, two waiting
                // for Download) while Meeting audio still waits and Calendar is not set up.
                MeetingAudioStepState(
                    mode: .firstUse, phase: .rows, audio: .waiting(showsSettings: true), calendar: .notRequested,
                    models: [
                        model(ModelRegistry.sileroVad, phase: .downloading(0.42)),
                        model(ModelRegistry.localVqe, phase: .missing),
                        model(ModelRegistry.speakerSeparation, phase: .missing),
                    ])
            }
        }

        private static func rows(
            phase: MeetingAudioStepState.Phase, audio: MeetingAudioRowState, calendar: MeetingCalendarRowState
        ) -> MeetingAudioStepState {
            let ready = ModelRegistry.meetings.map { spec in
                model(spec, phase: .ready(hallmark: LedgerRow.hallmark(for: spec)))
            }
            return MeetingAudioStepState(
                mode: .firstUse, phase: phase, audio: audio, calendar: calendar, models: ready)
        }

        private static func model(_ spec: ModelSpec, phase: MeetingModelPhase) -> MeetingModelRow {
            var row = MeetingModelRows.row(spec, readiness: .missing)
            row.phase = phase
            return row
        }
    }
#endif
