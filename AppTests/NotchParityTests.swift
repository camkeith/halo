import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Halo at the notch and Halo on the floating bar are one product (add-notch-meetings D12): every state and property
/// of the bar and every status menu item has a notch form, or a written reason for having none. A change that adds a
/// `FloatingBarKind`, a stored property of `FloatingBarModel` or a status menu item adds its row here, or this suite
/// fails (or does not compile) and names it.
@MainActor @Suite struct NotchParityTests {
    // MARK: Bar states

    /// One sample per bar state. The three `switch`es below have no `default`, so a new `FloatingBarKind` does not
    /// compile until it has a state here, a sample, a notch form and a way to reach it.
    enum BarState: String, CaseIterable {
        case hidden, listening, writing, ready, paused, notice, meetingRecording, meetingPaused

        init(_ kind: FloatingBarKind) {
            switch kind {
            case .hidden: self = .hidden
            case .listening: self = .listening
            case .writing: self = .writing
            case .ready: self = .ready
            case .paused: self = .paused
            case .notice: self = .notice
            case .meeting(.recording): self = .meetingRecording
            case .meeting(.paused): self = .meetingPaused
            }
        }

        var sample: FloatingBarKind {
            switch self {
            case .hidden: .hidden
            case .listening: .listening(labeled: true)
            case .writing: .writing(labeled: true)
            case .ready: .ready(labeled: true)
            case .paused: .paused(labeled: true)
            case .notice: .notice(NoticeCatalog.l1(count: 1))
            case .meetingRecording: .meeting(.recording(elapsed: 754, level: -18))
            case .meetingPaused: .meeting(.paused(elapsed: 754))
            }
        }
    }

    enum Rendition: Equatable {
        /// The notch's shape for this state, with the state's own mark in the leading wing.
        case drawn(NotchShapeState)
        case excluded(String)
    }

    static func rendition(of kind: FloatingBarKind) -> Rendition {
        switch kind {
        case .hidden: .drawn(.rest)
        case .listening, .writing, .ready, .paused: .drawn(.compactCapture(hovered: false))
        case .notice: .excluded("Every notice is one toast, the same on both surfaces")
        case .meeting: .drawn(.meeting)
        }
    }

    /// Takes the notices, as the app's presenter does.
    private final class Toasts: NoticeToastSink {
        private(set) var shown: [HaloNotice] = []
        func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter) {
            if let notice { shown.append(notice.notice) }
        }
    }

    /// Brings the renderer into `state` through its own inputs.
    private static func drive(_ rig: NotchRig, into state: BarState) {
        let session = UUID()
        func listen() {
            rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
            rig.update { $0.state = .listening(.handsFree, sessionID: session) }
        }
        switch state {
        case .hidden: break
        case .listening: listen()
        case .paused:
            listen()
            rig.update { $0.state = .paused(.handsFree, sessionID: session) }
        case .writing:
            listen()
            rig.update { $0.state = .finalizing(sessionID: session) }
        case .ready:
            listen()
            rig.update { $0.state = .finalizing(sessionID: session) }
            rig.update { $0.state = .inserted(.verified, appName: "Notes") }
        case .notice: rig.notices.recovered(count: 1, newestID: "parity")
        case .meetingRecording:
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 754))
        case .meetingPaused:
            rig.host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 754))
        }
    }

    @Test(arguments: BarState.allCases) func theNotchDrawsEveryBarState(state: BarState) async {
        #expect(BarState(state.sample) == state)
        let rig = NotchRig()
        let toasts = Toasts()
        rig.notices.toast = toasts
        Self.drive(rig, into: state)
        switch Self.rendition(of: state.sample) {
        case .drawn(let shape):
            #expect(rig.host.committed ?? .rest == shape, "\(state) at the notch")
            guard shape != .rest else { return }
            // The mark in the wing is the same bar state (Writing follows the ribbon's 150 ms hold).
            let drawn = await eventually {
                guard case .live(let mark)? = rig.host.committedContent?.leading else { return false }
                return BarState(mark.kind) == state
            }
            #expect(drawn, "the wing's mark is not \(state)")
        case .excluded(let reason):
            #expect(!reason.isEmpty)
            #expect(rig.host.committed == nil, "\(state) is drawn at the notch, so it needs a notch form here")
            #expect(!toasts.shown.isEmpty)
        }
    }

    // MARK: Bar properties

    enum Form: Equatable {
        /// Where the notch shows the same fact.
        case drawn(String)
        case excluded(String)
    }

    /// Other changes extend the bar with a property, not a state, which the `switch` above cannot see. The wing's mark
    /// is a `FloatingBarModel` too, so what the mark draws is the same on both surfaces.
    static let properties: [String: Form] = [
        "kind": .drawn("NotchShapeState, checked above"),
        "fill": .drawn("the wing's mark"),
        "showStreak": .drawn("the wing's mark"),
        "reduceMotion": .drawn("the wing's stills and the shapes' cross-fades"),
        "startedAt": .drawn("the trailing wing's timer (`IslandMachine.elapsed`)"),
        "frozenElapsed": .drawn("the trailing wing's timer, held while paused and writing"),
        "finalizingSince": .drawn("the wing's mark holds its ribbon for the same 150 ms"),
        "command": .drawn("the wider wings with the word Command"),
        "writingNote": .drawn("the writing dial's meta row and the VoiceOver value"),
        "language": .drawn("the code in the wing while listening, and the VoiceOver value"),
        "markOnly": .excluded(
            "Only while Halo is hidden and its status item is behind the housing: the bar then draws the bare mark "
                + "for either surface"),
    ]

    /// The names in `names` without a row in `table`, then the rows of `table` nothing uses.
    static func differences<Value>(_ names: Set<String>, _ table: [String: Value]) -> [String] {
        names.subtracting(table.keys).sorted().map { "\($0) has no row" }
            + Set(table.keys).subtracting(names).sorted().map { "\($0) is only in the table" }
    }

    @Test func everyBarPropertyHasANotchFormOrAReason() {
        let names = Set(Mirror(reflecting: FloatingBarModel()).children.compactMap(\.label))
        #expect(names.count > 5, "Mirror reads the stored properties")
        #expect(Self.differences(names, Self.properties) == [])
        for (name, form) in Self.properties {
            switch form {
            case .drawn(let text), .excluded(let text): #expect(!text.isEmpty, "\(name)")
            }
        }
    }

    // MARK: Status menu items

    enum Place: Equatable {
        /// A dial control with the same title (`DialCatalog.menuTitle`).
        case control(DialControlID)
        /// A row of the dial's More menu with the same title.
        case more
        /// Drawn at the notch without a control.
        case drawn(String)
        case excluded(String)
    }

    static let menuItems: [String: Place] = [
        "Start Dictation": .control(.start),
        "Insert Now": .control(.insert),
        "Pause Dictation": .control(.pause),
        "Resume Dictation": .control(.pause),
        "Cancel Dictation": .control(.cancel),
        "Paste Last Transcript": .control(.paste),
        "Copy Last Transcript": .control(.copy),
        "Open Dictations": .control(.dictations),
        "Microphone": .control(.microphone),
        "Ask Halo…": .control(.quickAsk),
        "Record Meeting": .control(.recordMeeting),
        "Stop Recording Meeting": .control(.recordMeeting),
        "Record Zoom call": .control(.recordMeeting),
        "Pause Meeting": .control(.pauseMeeting),
        "Resume Meeting": .control(.pauseMeeting),
        "Open Meeting": .control(.openMeeting),
        "Mark Moment": .control(.markMoment),
        "Show Live Captions": .control(.captions),
        "Hide Live Captions": .control(.captions),
        "Paste Last Transcript as Spoken": .more,
        "Copy Last Transcript as Spoken": .more,
        "Undo AI Edit": .more,
        "Language": .more,
        "Clean Up Dictation": .more,
        "Listening Mode": .more,
        "Hide While Presenting": .more,
        "Hide Halo": .more,
        "Open Halo": .more,
        "Settings…": .more,
        "Recording 0:12:34": .drawn("the meeting's wings: the mark, the dot and the timer"),
        "Paused 0:12:34": .drawn("the meeting's wings: the paused mark, the dot and the timer"),
        "Show Halo": .excluded("While Halo is hidden the notch opens no dial"),
        "Show Halo Controls": .excluded("It opens the dial itself"),
        "Teach Halo the Selected Word": .excluded("It reads the app in front; its shortcut works there"),
        "Teach Halo the Copied Word": .excluded("It reads the app in front; its shortcut works there"),
        "Recovered Dictations": .excluded("The recovery toast opens them, on either surface"),
        "Continue: Budget": .excluded("Quick Ask, in the dial, comes back with its hidden chat"),
        "Writing in 1 chat": .excluded("Ask's progress; its answer comes as a toast on either surface"),
        "Halo Needs Attention": .excluded("Its problem comes as a toast on either surface; this opens a window"),
        "Finish Setting Up Halo…": .excluded("Onboarding has its own window until it is done"),
        "Parakeet Ultra · On this Mac": .excluded("A fact about the next dictation, not an action"),
        "Open Today": .excluded("A page of the main window, which Open Halo in More opens"),
        "Keyboard Shortcuts…": .excluded("Each control shows its own chord"),
        "Diagnostics…": .excluded("A window for problems, reached from the menus"),
        "Quit Halo": .excluded("A menu command only, so no click at the notch quits Halo"),
    ]

    typealias Dictation = StatusItemController.Dictation
    typealias Meeting = StatusItemController.Meeting

    /// Every status menu the app can show, one state at a time: no single state has every title (Pause and Resume
    /// share an item).
    private static func menus() -> [StatusItemController.Menu] {
        let session = UUID()
        func menu(
            _ dictation: Dictation, _ meeting: Meeting = Meeting(), attention: Bool = false, onboarded: Bool = true,
            hide: CaptureHideState = .shown
        ) -> StatusItemController.Menu {
            let tools = NotchMenuParityTests.FakeTools()
            tools.hide = hide
            let menu = StatusItemController.Menu()
            menu.actions = StatusItemController.Actions(
                start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false })
            menu.tools = tools.tools
            menu.installQuickAsk(
                shortcut: nil, lookup: .fixed(),
                actions: .init(
                    summon: {}, continueChat: { ("c1", "Budget") }, openChat: { _ in }, openAsk: {}))
            menu.setAskActivity(["c1": .waitingForModel], now: .distantPast)
            menu.setAskActivity(["c1": .writing(since: .distantPast)], now: Date())
            menu.update(
                layout: .make(attention: attention, onboardingComplete: onboarded), onboardingComplete: onboarded,
                content: StatusItemController.Content.make(dictation, meeting: meeting),
                shortcuts: NotchMenuParityTests.chords)
            menu.refreshTools(withSubmenus: true)
            return menu
        }
        let idle = Dictation(
            transcript: NotchMenuParityTests.transcript, engine: .ultra, recoveredID: "recovered")
        return [
            menu(idle), menu(idle, attention: true), menu(idle, onboarded: false),
            menu(idle, hide: .hiddenForOneHour),
            menu(Dictation(state: .listening(.handsFree, sessionID: session), engine: .ultra)),
            menu(Dictation(state: .paused(.handsFree, sessionID: session), engine: .ultra)),
            menu(idle, Meeting(activity: .recording("m1"), elapsedMilliseconds: 754_000)),
            menu(idle, Meeting(activity: .paused("m1"), elapsedMilliseconds: 754_000, captionsOn: true)),
            menu(idle, Meeting(offerAppName: "Zoom", offerPID: 900)),
        ]
    }

    @Test func everyStatusMenuItemHasANotchFormOrAReason() {
        let titles = Set(
            Self.menus().flatMap { $0.menu.items }.filter { !$0.isSeparatorItem && !$0.title.isEmpty }.map(\.title))
        // The two editions name Teach Halo differently; each build has one.
        let otherEdition =
            HaloEdition.isAppStore ? "Teach Halo the Selected Word" : "Teach Halo the Copied Word"
        #expect(Self.differences(titles, Self.menuItems.filter { $0.key != otherEdition }) == [])
    }

    /// A row that says "a dial control" or "in More" is one: some dial has the control, under the same words, and
    /// More has the row.
    @Test func everyPlacedMenuItemIsThere() {
        let last = LastDictationInput(status: .pasteable(prefix: nil), time: "14:02", endedAt: 0)
        let layouts: [DialInputs.Layout] = [
            .rest, .capturing(pushToTalk: false, paused: false), .capturing(pushToTalk: false, paused: true),
            .meeting(paused: false), .meeting(paused: true),
        ]
        let controls = Set(
            layouts.flatMap { layout in
                DialCatalog.slots(
                    for: DialInputs(
                        layout: layout, lastDictation: last, quickAsk: .init(chord: nil), record: .init()))
            }.compactMap { $0?.id })
        let rig = NotchToolsRig()
        rig.last = LastTranscript(
            text: "Send it.", rawText: "um send it", language: .en, time: Date(), cancelled: false, sessionID: UUID())
        rig.sync()
        let more = Set(rig.tools.moreMenu().items.map(\.title))
        for (title, place) in Self.menuItems {
            switch place {
            case .control(let id):
                #expect(controls.contains(id), "no dial has \(title)")
                let titles = [false, true].flatMap { flag in
                    [
                        DialCatalog.menuTitle(id, paused: flag, meetingOpen: flag, captionsOn: flag),
                        DialCatalog.recordOfferTitle(appName: "Zoom"),
                    ]
                }
                #expect(titles.contains(title), "\(title) is not \(id)'s title")
            case .more: #expect(more.contains(title), "More has no \(title)")
            case .drawn(let text), .excluded(let text): #expect(!text.isEmpty, "\(title)")
            }
        }
    }

    /// The tables' own check can fail: it names an item without a row, and a row without an item.
    @Test func aMissingRowIsNamed() {
        var table = Self.menuItems
        table["Pause Meeting"] = nil
        #expect(Self.differences(["Pause Meeting"], table).first == "Pause Meeting has no row")
        #expect(Self.differences(["kind"], ["kind": 1, "gone": 2]) == ["gone is only in the table"])
        #expect(Self.differences(Set(Self.properties.keys), Self.properties).isEmpty)
    }
}
