import Foundation
import HaloCore

// The meeting page's values (add-meeting-capture D16): pure inputs in, display state out. No store and no HaloData
// import; the App maps a stored meeting into `MeetingViewInput`, and fixtures build one from fixed values.

/// Whose words a row holds: the microphone track or the call audio track (D1).
public enum MeetingSpeaker: String, Sendable, Equatable {
    case me
    case others
}

/// One transcript segment on the meeting timeline.
public struct MeetingSegmentInput: Equatable, Sendable, Identifiable {
    public var id: String
    public var speaker: MeetingSpeaker
    public var startMilliseconds: Int
    public var endMilliseconds: Int
    public var text: String
    /// From the final pass; live caption segments are false.
    public var isFinal: Bool
    /// The separated speaker the line belongs to (add-meeting-speakers); nil when none was told apart.
    public var speakerID: String?

    public init(
        id: String, speaker: MeetingSpeaker, startMilliseconds: Int, endMilliseconds: Int, text: String, isFinal: Bool,
        speakerID: String? = nil
    ) {
        self.id = id
        self.speaker = speaker
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
        self.isFinal = isFinal
        self.speakerID = speakerID
    }
}

/// Why a stretch of the meeting has no words (D4).
public enum MeetingGapReason: Sendable, Equatable {
    case paused
    /// A dictation muted the microphone track.
    case dictation
    /// The call audio track was lost or not yet allowed.
    case callAudioLost
}

/// A gap on the meeting timeline. A nil speaker covers both tracks.
public struct MeetingGapInput: Equatable, Sendable {
    public var speaker: MeetingSpeaker?
    public var startMilliseconds: Int
    public var endMilliseconds: Int
    public var reason: MeetingGapReason

    public init(speaker: MeetingSpeaker?, startMilliseconds: Int, endMilliseconds: Int, reason: MeetingGapReason) {
        self.speaker = speaker
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.reason = reason
    }
}

/// A moment the person marked while the meeting recorded (add-notch-meetings D14).
public struct MeetingMarkInput: Equatable, Sendable {
    public var id: String
    public var milliseconds: Int

    public init(id: String, milliseconds: Int) {
        self.id = id
        self.milliseconds = milliseconds
    }
}

/// Where the meeting is in its life.
public enum MeetingPhase: Equatable, Sendable {
    case recording
    case paused
    /// Stopped or recovered, waiting for or running its final pass.
    case writing
    case done
    /// The final pass stopped at this point of the meeting timeline.
    case failed(stoppedMilliseconds: Int)
}

/// What the meeting's language gets on this Mac (D9).
public enum MeetingLanguageSupport: Sendable, Equatable {
    /// Live captions and the final pass (an Ultra language).
    case live
    /// No live captions; the final pass writes the transcript (Japanese and Chinese through `SpeechTranscriber`).
    case afterMeeting
    /// No engine for it on this Mac.
    case none
}

/// One language the header's menu offers: its raw id and display name.
public struct MeetingLanguageOption: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The echo remover's state when the final pass could not remove echo (D10).
public enum MeetingEchoState: Equatable, Sendable {
    case notDownloaded
    case downloading
    case downloaded
}

/// The meeting's inputs, from its stored record and the app's live state.
public struct MeetingViewInput: Equatable, Sendable {
    public var id: String
    /// Nil or empty reads "Meeting".
    public var title: String?
    public var startedAt: Date
    /// Set once the meeting stopped; the hallmark's time.
    public var endedAt: Date?
    /// The meeting's length so far on its timeline.
    public var durationMilliseconds: Int
    /// The call app's display name.
    public var sourceApp: String?
    public var language: MeetingLanguageOption
    public var languages: [MeetingLanguageOption]
    public var languageSupport: MeetingLanguageSupport
    /// The language picked after the transcript was written, until Redo Final Transcript runs.
    public var redoLanguage: String?
    public var phase: MeetingPhase
    public var inPerson: Bool
    /// False when Meeting audio was not allowed or skipped, so only your side was recorded.
    public var othersCaptured: Bool
    /// The renamed call audio label; nil reads "Others".
    public var othersLabel: String?
    /// The speakers the final pass told apart (add-meeting-speakers).
    public var speakers: [MeetingSpeakerNames.Speaker]
    /// The speaker model's state, for the Speakers sheet.
    public var speakerModel: MeetingEchoState
    /// The track a final pass tells apart (yours in person, the call's otherwise) still has audio.
    public var separableAudio: Bool
    public var segments: [MeetingSegmentInput]
    public var gaps: [MeetingGapInput]
    public var marks: [MeetingMarkInput]
    /// Display name of the final pass's engine ("Parakeet Ultra").
    public var finalEngine: String?
    public var finalMilliseconds: Int?
    /// Set when the final pass could not remove echo on speakers.
    public var echo: MeetingEchoState?
    /// The meeting still has audio, so the final pass can run again.
    public var audioKept: Bool
    /// When retention erases a failed meeting's audio (#193); nil keeps it, or the meeting has not failed.
    public var audioDeletedOn: Date?
    /// Resume is still offered after an automatic stop (2 minutes).
    public var canResume: Bool
    public var timeZone: TimeZone
    /// The date order and hour cycle of the start and the hallmark's time (the Mac's own setting by default).
    public var locale: Locale

    public init(
        id: String, title: String?, startedAt: Date, endedAt: Date? = nil, durationMilliseconds: Int,
        sourceApp: String? = nil, language: MeetingLanguageOption, languages: [MeetingLanguageOption] = [],
        languageSupport: MeetingLanguageSupport = .live, redoLanguage: String? = nil, phase: MeetingPhase,
        inPerson: Bool = false, othersCaptured: Bool = true, othersLabel: String? = nil,
        speakers: [MeetingSpeakerNames.Speaker] = [], speakerModel: MeetingEchoState = .notDownloaded,
        separableAudio: Bool = true, segments: [MeetingSegmentInput] = [], gaps: [MeetingGapInput] = [],
        marks: [MeetingMarkInput] = [], finalEngine: String? = nil,
        finalMilliseconds: Int? = nil, echo: MeetingEchoState? = nil, audioKept: Bool = true,
        audioDeletedOn: Date? = nil, canResume: Bool = false, timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationMilliseconds = durationMilliseconds
        self.sourceApp = sourceApp
        self.language = language
        self.languages = languages
        self.languageSupport = languageSupport
        self.redoLanguage = redoLanguage
        self.phase = phase
        self.inPerson = inPerson
        self.othersCaptured = othersCaptured
        self.othersLabel = othersLabel
        self.speakers = speakers
        self.speakerModel = speakerModel
        self.separableAudio = separableAudio
        self.segments = segments
        self.gaps = gaps
        self.marks = marks
        self.finalEngine = finalEngine
        self.finalMilliseconds = finalMilliseconds
        self.echo = echo
        self.audioKept = audioKept
        self.audioDeletedOn = audioDeletedOn
        self.canResume = canResume
        self.timeZone = timeZone
        self.locale = locale
    }

    /// The segments the page shows: a track that has final segments shows only those. Playback follows the same ones.
    public var shownSegments: [MeetingSegmentInput] {
        let finalTracks = Set(segments.filter(\.isFinal).map(\.speaker))
        return segments.filter { $0.isFinal == finalTracks.contains($0.speaker) }
    }
}

/// A button inside the meeting page's notes.
public enum MeetingNoteAction: Equatable, Sendable {
    /// Opens the Meeting audio row.
    case turnOnMeetingAudio
    case downloadEchoRemover
    case redoFinalTranscript
    case retry

    public var title: String {
        switch self {
        case .turnOnMeetingAudio: "Turn On"
        case .downloadEchoRemover: "Download"
        case .redoFinalTranscript: "Redo Final Transcript"
        case .retry: "Retry"
        }
    }
}

/// One note under the header: a sentence, its glyph and at most one action.
public struct MeetingNote: Equatable, Sendable, Identifiable {
    public var id: String { text }
    public var text: String
    public var status: HealthStatus
    public var action: MeetingNoteAction?
    /// A quiet line under the action ("20 MB · Downloads from huggingface.co").
    public var caption: String?

    public init(text: String, status: HealthStatus, action: MeetingNoteAction? = nil, caption: String? = nil) {
        self.text = text
        self.status = status
        self.action = action
        self.caption = caption
    }
}

/// One transcript row (DESIGN.md Transcript).
public struct MeetingRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var speaker: MeetingSpeaker
    /// "12:04" on the meeting timeline.
    public var time: String
    /// The speaker's name, always set (VoiceOver and the collapsed line use it).
    public var speakerName: String
    /// The separated speaker the label shows, after joins; nil for a track's own label (add-meeting-speakers).
    public var speakerID: String?
    /// True on the first row of a turn: the gutter shows the speaker only when it changes.
    public var showsSpeaker: Bool
    public var text: String
    /// Me text is ink, Others text ink-2, so "me versus them" reads without color.
    public var textToken: ColorToken
    /// Both gutter labels are ink-2.
    public var labelToken: ColorToken { HaloTokens.Color.ink2 }
    /// The Others label's help tag and VoiceOver hint; nil for Me.
    public var speakerHint: String?

    /// "Others, 12:04, <text>".
    public var accessibilityLabel: String { "\(speakerName), \(time), \(text)" }
    /// The gutter's label, isolated so a name that mixes directions keeps its own order.
    public var gutterName: String { MeetingSpeakerNames.isolated(speakerName) }
    /// The gutter's help tag: the track's hint, or for a separated speaker the whole name, isolated (a long name is
    /// cut in its gutter).
    public var gutterHelp: String { speakerHint ?? (speakerID == nil ? "" : MeetingSpeakerNames.isolated(speakerName)) }
}

/// A gap row ("Paused", "You dictated here", "Halo couldn't hear the call here").
public struct MeetingGapRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var time: String
    public var text: String
}

/// A marked moment ("Marked 12:04"), before the words that were being said then.
public struct MeetingMarkRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
}

/// A transcript item in time order.
public enum MeetingTranscriptItem: Equatable, Sendable, Identifiable {
    case row(MeetingRow)
    case gap(MeetingGapRow)
    case mark(MeetingMarkRow)

    public var id: String {
        switch self {
        case .row(let row): "row:\(row.id)"
        case .gap(let gap): "gap:\(gap.id)"
        case .mark(let mark): "mark:\(mark.id)"
        }
    }
}

/// The header's record controls.
public enum MeetingRecordControls: Equatable, Sendable {
    case none
    /// Pause and Stop.
    case recording
    /// Resume and Stop.
    case paused
    /// Resume after an automatic stop.
    case resumable
}

/// What the meeting page shows.
public struct MeetingViewState: Equatable, Sendable {
    public var id: String
    public var title: String
    /// "2026-12-07 14:02 · 0:42:10" in Martian Mono.
    public var meta: String
    public var sourceApp: String?
    public var language: MeetingLanguageOption
    public var languages: [MeetingLanguageOption]
    public var inPerson: Bool
    public var controls: MeetingRecordControls
    public var items: [MeetingTranscriptItem]
    /// Recording or paused: the live edge, the now rule and Jump to live belong to it.
    public var isLive: Bool
    public var notes: [MeetingNote]
    /// "Writing the final transcript" while the final pass runs.
    public var progress: String?
    public var hallmark: String?
    /// The toolbar menu.
    public var renameEnabled: Bool
    /// Rename Call Audio is hidden once the call's people were told apart: each has a name of their own.
    public var renameShown: Bool
    /// Speakers… in the menu, and a click on a speaker's name: a finished meeting only, and never when the sheet
    /// would have nothing to offer (`MeetingSpeakersSheetState.Content.unavailable`).
    public var speakersShown: Bool
    public var speakers: MeetingSpeakersSheetState
    public var othersLabel: String
    public var redoTitle: String
    public var redoEnabled: Bool
    /// Redo asks first once a speaker has a name: the new pass keeps a name only for a speaker it finds again (D8).
    public var redoAsks: Bool {
        guard case .speakers(let rows) = speakers.content else { return false }
        return rows.contains { !$0.name.isEmpty }
    }
    public var deleteEnabled: Bool
    /// Redact waits for the final transcript: a pass that is still writing would be refused.
    public var redactEnabled: Bool

    public static let defaultTitle = "Meeting"
    public static let meLabel = "Me"
    public static let inTheRoomLabel = "In the room"
    public static let othersLabelDefault = "Others"
    public static let othersHint = "Everyone you heard through your Mac."
    public static let renameCallAudio = "Rename Call Audio…"
    public static let renameHint = "Best for one-to-one calls"
    public static let renameTitle = "Rename Call Audio"
    public static let renameButton = "Rename"
    public static let deleteMeeting = "Delete Meeting…"
    public static let deleteQuestion = "Delete this meeting?"
    public static let deleteMessage =
        "It stays in Trash for 30 days with its audio and transcript, and Restore puts it back."
    public static let deleteButton = "Delete Meeting"
    public static let redoQuestion = "Write the final transcript again?"
    public static let redoMessage =
        "Names stay with the speakers Halo finds again. If it does not find a speaker you named, that name is removed."
    public static let redact = "Redact\u{2026}"
    public static let redactQuestion = "Redact what was said here?"
    public static let redactMessage =
        "Halo erases these words and silences the call for as long as they lasted, on both sides. The meeting's "
        + "summary and action items go too, because they may repeat them, and so do answers in Ask that used this "
        + "meeting. This can't be undone. Files you exported are not changed."
    public static let redactButton = "Redact"
    public static let playFromHere = "Play from Here"
    /// In the menus of a line, where some of its words may be selected: it takes the whole line.
    public static let rememberLine = "Remember Line\u{2026}"
    /// The help tag of the button beside a line that opens its menu.
    public static let lineActions = "Line actions"
    /// "Play from 12:04".
    static func playFrom(_ time: String) -> String { "Play from \(time)" }
    public static let nothingSaid = "Nothing said yet."
    public static let jumpToLive = "Jump to live"
    public static let readLatestCaption = "Read latest caption"
    public static let writing = "Writing the final transcript"
    public static let inPersonTitle = "In person"
    public static let languageTitle = "Language"
    public static let pause = "Pause"
    public static let resume = "Resume"
    public static let stop = "Stop"
    public static let mySideOnly = "Only your side was recorded. Turn on Meeting audio."
    public static let echoNotRemoved = "Echo wasn't removed: the echo remover isn't downloaded."
    public static let echoDownloadCaption = "20 MB \u{00B7} Downloads from huggingface.co"
    public static let echoDownloading = "Downloading the echo remover"
    public static let pausedGap = "Paused"
    public static let dictationGap = "You dictated here"
    public static let removeMark = "Remove Mark"
    /// "Marked 12:04", in the row times' format.
    static func marked(_ milliseconds: Int) -> String { "Marked \(time(milliseconds))" }
    public static let callAudioGap = "Halo couldn't hear the call here"
    /// Call audio gaps shorter than this are device switches nobody would read; they are not drawn.
    public static let shortestCallAudioGap = 1_000

    /// While recording, the transcript comes when the meeting ends; once it has ended, it is being written.
    public static func liveCaptionsUnavailable(_ language: String, writing: Bool = false) -> String {
        "Live captions aren't available in \(language). "
            + (writing ? "Halo is writing the transcript now." : "Halo writes the transcript when the meeting ends.")
    }

    public static func noEngine(_ language: String) -> String {
        "Halo can't transcribe \(language) on this Mac. The audio is kept, so you can pick another language."
    }

    public static func stopped(at time: String) -> String {
        "Transcription stopped at \(time). Audio is safe."
    }

    /// A failed pass whose audio retention erases on `day` (#193).
    public static func stopped(at time: String, keptUntil day: String) -> String {
        "Transcription stopped at \(time). Halo keeps the audio until \(day), so you can try again."
    }

    /// "December 21, 2026" in the Mac's date order.
    static func day(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = timeZone
        style.locale = locale
        return date.formatted(style)
    }

    public static func redo(in language: String?) -> String {
        language.map { "Redo Final Transcript in \($0)" } ?? "Redo Final Transcript"
    }

    /// Jump to live shows while the meeting is live and the transcript is scrolled away from its end.
    public func showsJumpToLive(atEnd: Bool) -> Bool { isLive && !atEnd }

    /// The newest confirmed row, as VoiceOver reads it; nil before anything was said.
    public var latestCaption: String? {
        items.reversed().lazy.compactMap { item -> String? in
            if case .row(let row) = item { return row.accessibilityLabel }
            return nil
        }.first
    }

    /// The now rule, its label and the live dot: gold while listening, ink-3 while paused (gold means listening).
    public var nowToken: ColorToken { controls == .paused ? HaloTokens.Color.ink3 : HaloTokens.Color.goldInk }

    /// "Nothing said yet." with the live dot while recording with no row.
    public var emptyLine: String? {
        isLive && !items.contains { if case .row = $0 { true } else { false } } ? Self.nothingSaid : nil
    }

    /// The start as "12/04/2026 3:42 PM" (en_US) or "04/12/2026 15:42" (en_GB) in the meeting's time zone, in
    /// Martian Mono like every hallmark figure.
    static func timestamp(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return "\(LibraryFormat.numericDate(date, calendar: calendar)) \(clock(date, timeZone, locale))"
    }

    public static func make(_ input: MeetingViewInput) -> MeetingViewState {
        let others = input.othersLabel.flatMap { $0.isEmpty ? nil : $0 } ?? othersLabelDefault
        let isLive = input.phase == .recording || input.phase == .paused
        let title = input.title.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? defaultTitle
        let meta =
            "\(timestamp(input.startedAt, timeZone: input.timeZone, locale: input.locale)) \u{00B7} "
            + TimerFormat.meeting(input.durationMilliseconds / 1_000)
        let controls: MeetingRecordControls =
            switch input.phase {
            case .recording: .recording
            case .paused: .paused
            default: input.canResume ? .resumable : .none
            }
        let canRedo: Bool =
            switch input.phase {
            case .done, .failed: input.audioKept
            default: false
            }
        let speakers = MeetingSpeakersSheetState.make(input)
        return MeetingViewState(
            id: input.id, title: title, meta: meta, sourceApp: input.inPerson ? nil : input.sourceApp,
            language: input.language, languages: input.languages, inPerson: input.inPerson, controls: controls,
            items: items(input, others: others), isLive: isLive, notes: notes(input, canRedo: canRedo),
            progress: input.phase == .writing ? writing : nil, hallmark: hallmark(input),
            renameEnabled: !input.inPerson, renameShown: !input.speakers.contains { $0.track == .others },
            speakersShown: input.phase == .done && speakers.content != .unavailable, speakers: speakers,
            othersLabel: others,
            redoTitle: redo(in: input.redoLanguage),
            redoEnabled: canRedo, deleteEnabled: !isLive, redactEnabled: input.phase == .done)
    }

    /// Rows, gap rows and marks in time order, from the segments the page shows; a gap or a mark ends a turn, so the
    /// next row names its speaker.
    private static func items(_ input: MeetingViewInput, others: String) -> [MeetingTranscriptItem] {
        let segments = input.shownSegments
        let gaps = input.gaps.filter { gap in
            guard gap.reason == .callAudioLost else { return true }
            return !input.inPerson && input.othersCaptured
                && gap.endMilliseconds - gap.startMilliseconds >= shortestCallAudioGap
        }
        enum Entry {
            case segment(MeetingSegmentInput)
            case gap(Int, MeetingGapInput)
            /// Whether a mark at `time` stands before this entry: the words still being said then, or a gap that had not
            /// begun. The mark is placed by its own time and nothing is snapped, so the final transcript, which cuts the
            /// words anew, keeps it in the right place (add-notch-meetings D14).
            func follows(_ time: Int) -> Bool {
                switch self {
                case .segment(let segment): segment.endMilliseconds > time
                case .gap(_, let gap): gap.startMilliseconds > time
                }
            }
            var start: Int {
                switch self {
                case .segment(let segment): segment.startMilliseconds
                case .gap(_, let gap): gap.startMilliseconds
                }
            }
            /// At one instant a gap comes first, then Me, then Others.
            var rank: Int {
                switch self {
                case .gap: 0
                case .segment(let segment): segment.speaker == .me ? 1 : 2
                }
            }
        }
        let entries = (segments.map(Entry.segment) + gaps.enumerated().map { Entry.gap($0.offset, $0.element) })
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.start != rhs.element.start { return lhs.element.start < rhs.element.start }
                if lhs.element.rank != rhs.element.rank { return lhs.element.rank < rhs.element.rank }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        // A turn breaks where the track or the shown speaker changes.
        var previous: (MeetingSpeaker, String?)?
        var marks = input.marks.sorted { ($0.milliseconds, $0.id) < ($1.milliseconds, $1.id) }[...]
        func marksBefore(_ entry: Entry?) -> [MeetingTranscriptItem] {
            let due = marks.prefix { entry?.follows($0.milliseconds) ?? true }
            marks = marks.dropFirst(due.count)
            if !due.isEmpty { previous = nil }
            return due.map { .mark(MeetingMarkRow(id: $0.id, text: marked($0.milliseconds))) }
        }
        func item(_ entry: Entry) -> MeetingTranscriptItem {
            switch entry {
            case .gap(let index, let gap):
                previous = nil
                return .gap(
                    MeetingGapRow(
                        id: "\(index)-\(gap.startMilliseconds)", time: time(gap.startMilliseconds),
                        text: gapText(gap.reason)))
            case .segment(let segment):
                let isMe = segment.speaker == .me
                let label = MeetingSpeakerNames.label(
                    speakerID: segment.speakerID, track: isMe ? .me : .others, speakers: input.speakers,
                    callLabel: others, inPerson: input.inPerson)
                let shows = previous.map { $0.0 != segment.speaker || $0.1 != label.speakerID } ?? true
                previous = (segment.speaker, label.speakerID)
                // Only the call audio's own label stands for everyone heard through the Mac.
                let hint = !isMe && label.speakerID == nil ? othersHint : nil
                return .row(
                    MeetingRow(
                        id: segment.id, speaker: segment.speaker, time: time(segment.startMilliseconds),
                        speakerName: label.text, speakerID: label.speakerID,
                        showsSpeaker: shows, text: segment.text,
                        textToken: isMe ? HaloTokens.Color.ink : HaloTokens.Color.ink2, speakerHint: hint))
            }
        }
        var items: [MeetingTranscriptItem] = []
        for entry in entries { items += marksBefore(entry) + [item(entry)] }
        return items + marksBefore(nil)
    }

    private static func notes(_ input: MeetingViewInput, canRedo: Bool) -> [MeetingNote] {
        var notes: [MeetingNote] = []
        if !input.inPerson, !input.othersCaptured {
            notes.append(MeetingNote(text: mySideOnly, status: .attention, action: .turnOnMeetingAudio))
        }
        switch input.languageSupport {
        case .live:
            break
        case .afterMeeting:
            if input.phase == .recording || input.phase == .paused || input.phase == .writing {
                notes.append(
                    MeetingNote(
                        text: liveCaptionsUnavailable(input.language.name, writing: input.phase == .writing),
                        status: .info))
            }
        case .none:
            notes.append(MeetingNote(text: noEngine(input.language.name), status: .attention))
        }
        switch input.echo {
        case .notDownloaded:
            notes.append(
                MeetingNote(
                    text: echoNotRemoved, status: .info, action: .downloadEchoRemover, caption: echoDownloadCaption))
        case .downloading:
            notes.append(MeetingNote(text: echoNotRemoved, status: .info, caption: echoDownloading))
        case .downloaded:
            notes.append(
                MeetingNote(text: echoNotRemoved, status: .info, action: canRedo ? .redoFinalTranscript : nil))
        case nil:
            break
        }
        if case .failed(let stoppedMilliseconds) = input.phase {
            notes.append(
                MeetingNote(
                    text: !input.audioKept
                        ? "Transcription stopped at \(time(stoppedMilliseconds))."
                        : input.audioDeletedOn.map {
                            stopped(
                                at: time(stoppedMilliseconds),
                                keptUntil: day($0, timeZone: input.timeZone, locale: input.locale))
                        } ?? stopped(at: time(stoppedMilliseconds)), status: .attention,
                    action: input.audioKept ? .retry : nil))
        }
        return notes
    }

    /// "on this Mac · Parakeet Ultra · 1.4 s · 14:02" once the final transcript is written.
    private static func hallmark(_ input: MeetingViewInput) -> String? {
        guard input.phase == .done, let engine = input.finalEngine, let ms = input.finalMilliseconds else {
            return nil
        }
        let seconds = String(format: "%.1f s", Double(ms) / 1_000)
        return
            "on this Mac \u{00B7} \(engine) \u{00B7} \(seconds) \u{00B7} \(clock(input.endedAt ?? input.startedAt, input.timeZone, input.locale))"
    }

    private static func gapText(_ reason: MeetingGapReason) -> String {
        switch reason {
        case .paused: pausedGap
        case .dictation: dictationGap
        case .callAudioLost: callAudioGap
        }
    }

    /// A point on the meeting timeline: "12:04" under an hour, "1:02:03" from an hour.
    public static func time(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        guard seconds >= 3_600 else { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return TimerFormat.meeting(seconds)
    }

    /// The time of day in the locale's hour cycle, hour unpadded: "2:44 PM" in en_US, "14:44" in en_GB.
    static func clock(_ date: Date, _ timeZone: TimeZone, _ locale: Locale) -> String {
        var style = Date.FormatStyle().hour(.defaultDigits(amPM: .abbreviated)).minute(.twoDigits)
        style.locale = locale
        style.timeZone = timeZone
        // ICU puts a narrow no-break space before the day period; Martian Mono reads a plain space.
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
