import CoreGraphics
import Foundation

/// The dial's controls (improve-notch-island D12, report 17 §4.3). Every id has an SF Symbol; the chrome ids
/// `more`, `close`, `noticeAction`, `statusFigure` and `recent` have no status menu twin (D21).
public enum DialControlID: String, Sendable, CaseIterable {
    case start, insert, pause, cancel, paste, copy, pasteSpoken
    /// A More and status menu item, never a slot (D13).
    case undoAIEdit
    case dictations, recent, microphone, more, close, noticeAction, statusFigure
    /// Quick Ask (add-ask): at rest only, while Ask is available.
    case quickAsk
    /// Record Meeting at rest, Stop recording in the meeting dial (add-notch-meetings D8, D9).
    case recordMeeting
    /// Pause or resume the open meeting: the meeting dial's primary (D8).
    case pauseMeeting
    /// Open the meeting's page; the one meeting control that brings Halo forward (D8).
    case openMeeting
    /// Mark this moment of the recording (add-notch-meetings D14).
    case markMoment
    /// Show or hide the live captions card while a meeting is open (add-notch-meetings D13).
    case captions
}

/// What a control does when chosen. There is no do-nothing case: an id that cannot act is left out of its slot.
public enum DialAction: Sendable, Equatable {
    case openQuickAsk
    case startDictation
    case insertNow
    case togglePause
    case cancelDictation
    /// Writing's "Don't insert": cancel and keep the words for Paste Last.
    case cancelKeepingWords
    case pasteLast
    case copyLast
    case pasteLastAsSpoken
    case copyLastAsSpoken
    case toggleAIEdit
    case openDictations
    case toggleRecent
    case chooseMicrophone
    case showMore
    case closeNotice(presentationID: UUID?)
    case notice(HaloNotice, presentationID: UUID? = nil)
    /// Swap the status figure's notice in place.
    case showNoticeFigure(HaloNotice)
    /// Record meeting at rest: starts a meeting and never stops one (a first recording asks consent).
    case startMeeting
    /// Stop recording: stops the open meeting and never starts one.
    case stopMeeting
    /// Record the call Halo offers ("Record Zoom call"), only while that call is still the one offered: `pid` is the
    /// offered process, nil when the App did not pass one.
    case recordOffer(pid: Int32?, appName: String)
    /// Pause and Resume are separate so a second click or Return on Pause never resumes (add-notch-meetings D8).
    case pauseMeeting
    case resumeMeeting
    case openMeeting
    /// Store the time of the press while a meeting records (D14); a second press within 2 s is the same mark.
    case markMoment
    /// Show or hide the live captions card, one way each, so a second click never undoes the first (D13).
    case showCaptions(Bool)
}

/// One filled slot of the controls row: a 28 × 28 icon button (40 × 28 for the graphite primary).
public struct DialSlot: Sendable, Equatable {
    public var id: DialControlID
    public var symbol: String
    /// The help tag, the VoiceOver label and the hover caption; the reason when disabled.
    public var label: String
    /// Shown after the label in the hover caption (Martian Mono 11).
    public var chord: String?
    public var enabled: Bool
    public var primary: Bool
    /// Recent while the hub is open (`control-pressed-dark`).
    public var pressed: Bool
    public var action: DialAction
    /// The Option-click action, if any.
    public var alternate: DialAction?
    /// What Option-click does, after the label and chord in the hover caption ("Option: as spoken").
    public var alternateHint: String?

    public init(
        id: DialControlID, symbol: String, label: String, chord: String? = nil, enabled: Bool = true,
        primary: Bool = false, pressed: Bool = false, action: DialAction, alternate: DialAction? = nil,
        alternateHint: String? = nil
    ) {
        self.id = id
        self.symbol = symbol
        self.label = label
        self.chord = chord
        self.enabled = enabled
        self.primary = primary
        self.pressed = pressed
        self.action = action
        self.alternate = alternate
        self.alternateHint = alternateHint
    }

    /// The hover caption: the label, then the chord when one is bound and the control can act, then what Option-click
    /// does.
    public var caption: String {
        guard enabled else { return label }
        return [label, chord, alternateHint].compactMap { $0 }.joined(separator: " ")
    }

    /// What Option-click does, in words, for the help tag and the VoiceOver hint; nil without an alternate. VoiceOver
    /// and keyboard users reach the same command in More.
    public var alternateDescription: String? {
        switch alternate {
        case .pasteLastAsSpoken?: "Option-click pastes your words as spoken. Paste as Spoken is also in More."
        case .copyLastAsSpoken?: "Option-click copies your words as spoken. Copy as Spoken is also in More."
        default: nil
        }
    }

    /// The help tag: the label, then what Option-click does.
    public var help: String {
        alternateDescription.map { "\(label). \($0)" } ?? label
    }

    /// What a click runs: the alternate with Option held when the slot has one, otherwise its action.
    public func action(option: Bool) -> DialAction {
        option ? (alternate ?? action) : action
    }
}

/// The last dictation as the dial may use it (D14). The App maps `DictationOutcome`, `LastTranscript` and history
/// events into this HaloUI value (D25).
public struct LastDictationInput: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// Its words may be pasted. `prefix` names a non-inserted outcome for the meta row within 120 s
        /// (`DialCatalog.Prefix`); nil for an ordinary insert.
        case pasteable(prefix: String?)
        /// Refused by a password field: never shown, never pasted.
        case passwordField
        /// The user deleted it, so its words leave the notch at once.
        case deleted
        /// Transcription failed: nothing to paste (D10, D11).
        case notTranscribed
    }

    public var status: Status
    /// Cleanup changed the words, so Paste as Spoken applies.
    public var cleanedDiffers: Bool
    /// Where the words went ("Slack"), or nil when there was no destination to name.
    public var destination: String?
    /// The time it ended, already formatted ("14:02").
    public var time: String
    /// When it ended, on the same clock as `DialInputs.now`.
    public var endedAt: TimeInterval

    public init(
        status: Status, cleanedDiffers: Bool = false, destination: String? = nil, time: String,
        endedAt: TimeInterval
    ) {
        self.status = status
        self.cleanedDiffers = cleanedDiffers
        self.destination = destination
        self.time = time
        self.endedAt = endedAt
    }

    public var mayBePasted: Bool {
        if case .pasteable = status { return true }
        return false
    }
}

/// Everything the slot table reads, all HaloUI values (D25).
public struct DialInputs: Sendable, Equatable {
    public enum Layout: Sendable, Equatable {
        case rest
        /// Listening or paused; push-to-talk has no Insert or Pause.
        case capturing(pushToTalk: Bool, paused: Bool)
        case writing
        case notice(HaloNotice)
        /// A meeting is open and no dictation captures (add-notch-meetings D8); a dictation's layout wins while it
        /// runs.
        case meeting(paused: Bool)
    }

    public enum Speech: Sendable, Equatable {
        case ready, downloading, notReady
    }

    /// Bound chords as display strings; nil when unbound.
    public struct Chords: Sendable, Equatable {
        /// The dictation key ("Fn"); nil while VoiceOver reserves the configured Control and Option key.
        public var dictationKey: String?
        public var toggleDictation: String?
        public var pauseDictation: String?
        public var pasteLast: String?
        public var copyLast: String?
        public var openDictations: String?
        /// Record Meeting's recorded chord (Option-Cmd-R by default); the only place the dial reads it.
        public var recordMeeting: String?
        /// Mark Moment's recorded chord (Option-Cmd-B by default), Halo's only while a meeting records.
        public var markMoment: String?

        public init(
            dictationKey: String? = "Fn", toggleDictation: String? = nil, pauseDictation: String? = nil,
            pasteLast: String? = nil, copyLast: String? = nil, openDictations: String? = nil,
            recordMeeting: String? = nil, markMoment: String? = nil
        ) {
            self.dictationKey = dictationKey
            self.toggleDictation = toggleDictation
            self.pauseDictation = pauseDictation
            self.pasteLast = pasteLast
            self.copyLast = copyLast
            self.openDictations = openDictations
            self.recordMeeting = recordMeeting
            self.markMoment = markMoment
        }
    }

    /// Record Meeting at rest (add-notch-meetings D9): present once the library is open and meetings can start.
    public struct Record: Sendable, Equatable {
        /// The call Halo offers to record ("Zoom"); the control then records that call.
        public var offerAppName: String?
        /// The offered call's process, so the control records that call and no other.
        public var offerPID: Int32?
        public init(offerAppName: String? = nil, offerPID: Int32? = nil) {
            self.offerAppName = offerAppName
            self.offerPID = offerPID
        }
    }

    /// Quick Ask's chord while it is registered (add-ask D12); nil inputs leave the slot empty.
    public struct QuickAsk: Sendable, Equatable {
        public var chord: String?
        public init(chord: String?) { self.chord = chord }
    }

    public var quickAsk: QuickAsk?
    /// Nil while meetings are unavailable: slot 4 at rest is then empty or Paste as Spoken's alternate is all.
    public var record: Record?
    /// The live captions card is switched on; read only by the meeting layout (add-notch-meetings D13).
    public var captionsOn: Bool
    public var layout: Layout
    public var lastDictation: LastDictationInput?
    public var historyOn: Bool
    /// "Show recent dictations in the notch".
    public var showRecent: Bool
    /// Rows the hub would list now (the cache's rows before the last dictation, at most the metrics' n).
    public var shelfRowCount: Int
    public var hubOpen: Bool
    public var speech: Speech
    /// "Hold to talk" (else tap to start), for the rest hint.
    public var holdToTalk: Bool
    /// The frontmost app's name, or nil when unknown.
    public var frontmostApp: String?
    /// The selected input's name, or nil when unknown.
    public var microphone: String?
    /// Copy was chosen less than 1 s ago.
    public var copyConfirmed: Bool
    public var chords: Chords
    /// On the same clock as `LastDictationInput.endedAt`.
    public var now: TimeInterval

    public init(
        layout: Layout = .rest, lastDictation: LastDictationInput? = nil, historyOn: Bool = true,
        showRecent: Bool = false, shelfRowCount: Int = 0, hubOpen: Bool = false, speech: Speech = .ready,
        holdToTalk: Bool = true, frontmostApp: String? = nil, microphone: String? = nil,
        copyConfirmed: Bool = false, chords: Chords = Chords(), now: TimeInterval = 0, quickAsk: QuickAsk? = nil,
        record: Record? = nil, captionsOn: Bool = false
    ) {
        self.quickAsk = quickAsk
        self.record = record
        self.captionsOn = captionsOn
        self.layout = layout
        self.lastDictation = lastDictation
        self.historyOn = historyOn
        self.showRecent = showRecent
        self.shelfRowCount = shelfRowCount
        self.hubOpen = hubOpen
        self.speech = speech
        self.holdToTalk = holdToTalk
        self.frontmostApp = frontmostApp
        self.microphone = microphone
        self.copyConfirmed = copyConfirmed
        self.chords = chords
        self.now = now
    }

    /// Recent replaces Dictations in slot 5 only when the hub has a row to show (D15). Never over a meeting: the
    /// meeting dial has no Recent, so Show Halo Controls pressed again cannot open the shelf (add-notch-meetings D8).
    public var recentAvailable: Bool {
        if case .meeting = layout { return false }
        return historyOn && showRecent && shelfRowCount > 0
    }
}

/// The slot table, labels and menu titles (D12, D13, D14, D21). Pure.
public enum DialCatalog {
    public static let slotCount = 8
    /// The words stay outcome-labelled this long after the dictation (the menu line's window).
    public static let freshWindow: TimeInterval = NoticeQueue.menuLineLife

    /// Meta row prefixes for a non-inserted outcome within 120 s (D14).
    public enum Prefix {
        public static let copied = "Copied, not typed"
        public static let saved = "Saved to Dictations"
        public static let notInserted = "Not inserted"
        public static let cancelled = "Cancelled, not typed"
        public static let notTranscribed = "Not transcribed"
        public static let passwordField = "Not typed into a password field, not kept"
    }

    /// The leading x and width of each slot in the 296 pt content width.
    public static func slotFrame(_ index: Int) -> (x: CGFloat, width: CGFloat) {
        (NotchLayout.slotX[index], index == 0 ? 40 : 28)
    }

    /// Eight entries; nil is an empty, reserved slot.
    public static func slots(for inputs: DialInputs, noticePresentationID: UUID? = nil) -> [DialSlot?] {
        var row = [DialSlot?](repeating: nil, count: slotCount)
        switch inputs.layout {
        case .rest:
            row[0] = start(inputs)
            if let last = inputs.lastDictation, last.mayBePasted {
                // As spoken is the Option-click of Paste and Copy, as in the status menu (add-notch-meetings D9).
                row[1] = paste(inputs, spoken: last.cleanedDiffers)
                row[2] = copy(inputs, spoken: last.cleanedDiffers)
            }
            if let record = inputs.record { row[3] = recordMeeting(record, inputs) }
            row[4] = inputs.recentAvailable ? recent(inputs) : dictations(inputs)
            row[5] = microphone(inputs, capturing: false)
            if let ask = inputs.quickAsk {
                row[6] = DialSlot(
                    id: .quickAsk, symbol: "bubble.left", label: "Quick Ask", chord: ask.chord, action: .openQuickAsk)
            }
            row[7] = more
        case .capturing(let pushToTalk, let paused):
            if !pushToTalk {
                row[0] = DialSlot(
                    id: .insert, symbol: "checkmark", label: "Insert now", chord: inputs.chords.toggleDictation,
                    primary: true, action: .insertNow)
                row[1] = DialSlot(
                    id: .pause, symbol: paused ? "play.fill" : "pause.fill",
                    label: paused ? "Resume dictation" : "Pause dictation", chord: inputs.chords.pauseDictation,
                    action: .togglePause)
            }
            row[5] = microphone(inputs, capturing: true)
            row[6] = DialSlot(
                id: .cancel, symbol: "xmark", label: "Cancel dictation", chord: "Esc", action: .cancelDictation)
            row[7] = more
        case .writing:
            row[5] = microphone(inputs, capturing: true)
            row[6] = DialSlot(
                id: .cancel, symbol: "xmark", label: "Don't insert", chord: "Esc", action: .cancelKeepingWords)
            row[7] = more
        case .meeting(let paused):
            // Pause is the primary, not Stop: a stray Return in the pinned dial pauses and loses nothing (D8).
            let state: MeetingBarState = paused ? .paused(elapsed: 0) : .recording(elapsed: 0, level: 0)
            row[0] = DialSlot(
                id: .pauseMeeting, symbol: paused ? "play.fill" : "pause.fill", label: state.pauseAccessibilityLabel,
                primary: true, action: paused ? .resumeMeeting : .pauseMeeting)
            row[1] = DialSlot(
                id: .recordMeeting, symbol: "stop.fill", label: MeetingBarState.stopAccessibilityLabel,
                chord: inputs.chords.recordMeeting, action: .stopMeeting)
            row[2] = DialSlot(id: .openMeeting, symbol: "doc.text", label: "Open meeting", action: .openMeeting)
            // A paused meeting has no moment to mark, so its slot is empty.
            if !paused {
                row[3] = DialSlot(
                    id: .markMoment, symbol: "flag", label: "Mark moment", chord: inputs.chords.markMoment,
                    action: .markMoment)
            }
            var start = start(inputs)
            start.primary = false
            row[4] = start
            row[5] = DialSlot(
                id: .captions, symbol: "captions.bubble", label: captionsLabel(on: inputs.captionsOn),
                pressed: inputs.captionsOn, action: .showCaptions(!inputs.captionsOn))
            if let ask = inputs.quickAsk {
                row[6] = DialSlot(
                    id: .quickAsk, symbol: "bubble.left", label: "Quick Ask", chord: ask.chord, action: .openQuickAsk)
            }
            row[7] = more
        case .notice(let notice):
            if let action = notice.action {
                row[6] = DialSlot(
                    id: .noticeAction, symbol: action.symbol, label: action.verb,
                    action: .notice(notice, presentationID: noticePresentationID))
            }
            row[7] = DialSlot(
                id: .close, symbol: "xmark", label: "Close", action: .closeNotice(presentationID: noticePresentationID))
        }
        return row
    }

    /// The meta row at rest (D14, report 17 §3.3): the outcome within 120 s, else "destination · time", else
    /// the dictation hint.
    public static func metaRow(for inputs: DialInputs) -> String {
        let hint =
            inputs.chords.dictationKey.map { "\(inputs.holdToTalk ? "Hold" : "Press") \($0) to dictate" }
            ?? "VoiceOver uses Control and Option."
        guard let last = inputs.lastDictation else { return hint }
        let fresh = inputs.now - last.endedAt < freshWindow
        let plain = [last.destination, last.time].compactMap { $0 }.joined(separator: " \u{00B7} ")
        switch last.status {
        case .deleted:
            return hint
        case .passwordField:
            return fresh ? Prefix.passwordField : plain
        case .notTranscribed:
            return fresh ? "\(Prefix.notTranscribed) \u{00B7} \(last.time)" : plain
        case .pasteable(let prefix):
            guard fresh, let prefix else { return plain }
            return "\(prefix) \u{00B7} \(plain)"
        }
    }

    /// The meeting dial's meta row (add-notch-meetings D8).
    public static func meetingMetaRow(paused: Bool) -> String {
        paused ? "Recording paused" : "Recording \u{00B7} stays on this Mac"
    }

    /// The status menu's and the rest dial's title for a call Halo offers to record.
    public static func recordOfferTitle(appName: String) -> String { "Record \(appName) call" }

    /// The meta row for 4 s after Undo AI Edit or Redo AI Edit (D13).
    public static func aiEditConfirmation(undone: Bool) -> String {
        undone ? "Paste and Copy now use your words as spoken" : "Paste and Copy now use Halo's cleanup"
    }

    /// The status menu's title for a parity id (D21), or nil for the exempt chrome ids. `paused` names Resume for
    /// dictation and meetings alike; `meetingOpen` makes Record Meeting its Stop; `captionsOn` names Hide.
    public static func menuTitle(
        _ id: DialControlID, paused: Bool = false, aiEditUndone: Bool = false, meetingOpen: Bool = false,
        captionsOn: Bool = false
    ) -> String? {
        switch id {
        case .start: "Start Dictation"
        case .insert: "Insert Now"
        case .pause: paused ? "Resume Dictation" : "Pause Dictation"
        case .cancel: "Cancel Dictation"
        case .paste: "Paste Last Transcript"
        case .copy: "Copy Last Transcript"
        case .pasteSpoken: "Paste Last Transcript as Spoken"
        case .undoAIEdit: aiEditUndone ? "Redo AI Edit" : "Undo AI Edit"
        case .dictations: "Open Dictations"
        case .microphone: "Microphone"
        case .quickAsk: "Ask Halo…"
        case .recordMeeting: meetingOpen ? "Stop Recording Meeting" : "Record Meeting"
        case .pauseMeeting: paused ? "Resume Meeting" : "Pause Meeting"
        case .openMeeting: "Open Meeting"
        case .markMoment: "Mark Moment"
        case .captions: captionsOn ? "Hide Live Captions" : "Show Live Captions"
        case .more, .close, .noticeAction, .statusFigure, .recent: nil
        }
    }

    /// The AI edit row for a pasteable transcript (D13). Once undone, the current words are already raw.
    public static func aiEditMenuTitle(historyOn: Bool, cleanedDiffers: Bool, undone: Bool) -> String? {
        guard historyOn, cleanedDiffers || undone else { return nil }
        return menuTitle(.undoAIEdit, aiEditUndone: undone)
    }

    // MARK: Controls

    private static func captionsLabel(on: Bool) -> String { on ? "Hide live captions" : "Show live captions" }

    private static let more = DialSlot(id: .more, symbol: "ellipsis", label: "More", action: .showMore)

    private static func start(_ inputs: DialInputs) -> DialSlot {
        let chord = inputs.chords.toggleDictation ?? inputs.chords.dictationKey
        let label: String =
            switch inputs.speech {
            case .ready: "Start dictation"
            case .downloading: "Start dictation: model downloading"
            case .notReady: "Start dictation: speech model isn't ready"
            }
        return DialSlot(
            id: .start, symbol: "mic.fill", label: label, chord: chord, enabled: inputs.speech == .ready,
            primary: true, action: .startDictation)
    }

    /// The hover caption's note on a control whose Option-click uses the words as spoken (D9).
    public static let spokenHint = "Option: as spoken"

    private static func paste(_ inputs: DialInputs, spoken: Bool) -> DialSlot {
        let label = inputs.frontmostApp.map { "Paste into \($0)" } ?? "Paste last dictation"
        return DialSlot(
            id: .paste, symbol: "text.insert", label: label, chord: inputs.chords.pasteLast, action: .pasteLast,
            alternate: spoken ? .pasteLastAsSpoken : nil, alternateHint: spoken ? spokenHint : nil)
    }

    private static func copy(_ inputs: DialInputs, spoken: Bool) -> DialSlot {
        DialSlot(
            id: .copy, symbol: inputs.copyConfirmed ? "checkmark" : "doc.on.doc",
            label: inputs.copyConfirmed ? "Copied" : "Copy last dictation", chord: inputs.chords.copyLast,
            action: .copyLast, alternate: spoken ? .copyLastAsSpoken : nil, alternateHint: spoken ? spokenHint : nil)
    }

    /// Slot 4 at rest (D9): Record Meeting with its chord, or "Record Zoom call" while a call is offered.
    private static func recordMeeting(_ record: DialInputs.Record, _ inputs: DialInputs) -> DialSlot {
        guard let app = record.offerAppName else {
            return DialSlot(
                id: .recordMeeting, symbol: "record.circle", label: "Record meeting",
                chord: inputs.chords.recordMeeting, action: .startMeeting)
        }
        return DialSlot(
            id: .recordMeeting, symbol: "record.circle", label: recordOfferTitle(appName: app),
            action: .recordOffer(pid: record.offerPID, appName: app))
    }

    private static func dictations(_ inputs: DialInputs) -> DialSlot {
        DialSlot(
            id: .dictations, symbol: "tray.full", label: "Open Dictations", chord: inputs.chords.openDictations,
            action: .openDictations)
    }

    private static func recent(_ inputs: DialInputs) -> DialSlot {
        DialSlot(
            id: .recent, symbol: "rectangle.stack",
            label: inputs.hubOpen ? "Hide recent dictations" : "Show recent dictations", pressed: inputs.hubOpen,
            action: .toggleRecent)
    }

    private static func microphone(_ inputs: DialInputs, capturing: Bool) -> DialSlot {
        let label =
            capturing
            ? "Change the microphone after this dictation"
            : inputs.microphone.map { "Microphone: \($0)" } ?? "Microphone"
        return DialSlot(
            id: .microphone, symbol: "mic.and.signal.meter", label: label, enabled: !capturing,
            action: .chooseMicrophone)
    }
}

/// The one item in the band right of the housing in an open dial or hub (D12, report 17 §4.5).
public enum StatusFigure: Sendable, Equatable {
    case notice(HaloNotice)
    case download(modelName: String, percent: Int)

    public var symbol: String {
        switch self {
        case .notice(let notice): notice.role.badgeSymbol
        case .download: "arrow.down.circle"
        }
    }

    /// The short figure drawn instead of the glyph ("62%").
    public var figure: String? {
        switch self {
        case .notice: nil
        case .download(_, let percent): "\(percent)%"
        }
    }

    public var label: String {
        switch self {
        case .notice(let notice): notice.accessibilityTitle
        case .download(let name, let percent): "\(name) \(percent)% downloaded"
        }
    }

    /// The figure opens a notice, not the notice's effect.
    public var action: DialAction {
        switch self {
        case .notice(let notice): .showNoticeFigure(notice)
        case .download(let name, let percent): .showNoticeFigure(NoticeCatalog.b4(modelName: name, percent: percent))
        }
    }
}

/// The pinned dial's keyboard focus ring over enabled slots and, in the hub, the shelf rows (D17). Pure.
public struct PinnedFocus: Sendable, Equatable {
    public enum Position: Sendable, Equatable {
        /// An index into the eight slots (0 is slot 1).
        case slot(Int)
        case shelfRow(Int)
    }

    public enum Move: Sendable, Equatable {
        case left, right, up, down
    }

    public private(set) var position: Position?
    private var lastSlot: Int?

    /// Starts on the first enabled slot.
    public init(slots: [DialSlot?]) {
        lastSlot = Self.enabled(slots).first
        position = lastSlot.map { .slot($0) }
    }

    public mutating func move(_ move: Move, slots: [DialSlot?], shelfRows: Int) {
        let enabled = Self.enabled(slots)
        switch (position, move) {
        case (.slot(let index), .right):
            if let next = enabled.first(where: { $0 > index }) { focusSlot(next) }
        case (.slot(let index), .left):
            if let previous = enabled.last(where: { $0 < index }) { focusSlot(previous) }
        case (.slot, .down):
            if shelfRows > 0 { position = .shelfRow(0) }
        case (.shelfRow(let row), .down):
            if row + 1 < shelfRows { position = .shelfRow(row + 1) }
        case (.shelfRow(let row), .up):
            if row > 0 {
                position = .shelfRow(row - 1)
            } else if let slot = lastSlot ?? enabled.first {
                position = .slot(slot)
            }
        case (nil, _):
            if let first = enabled.first { focusSlot(first) }
        case (.slot, .up), (.shelfRow, .left), (.shelfRow, .right):
            break
        }
    }

    private mutating func focusSlot(_ index: Int) {
        lastSlot = index
        position = .slot(index)
    }

    private static func enabled(_ slots: [DialSlot?]) -> [Int] {
        slots.indices.filter { slots[$0]?.enabled == true }
    }
}
