import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Status menu parity with the dial (improve-notch-island D21, task 13.4): for each of the ten parity ids the status
/// menu item's title is `DialCatalog.menuTitle(id)` and its key equivalent is the named shortcut's chord (none for
/// Microphone and for Paste as Spoken, which is Paste's Option alternate; Cancel Dictation shows none, because Esc is
/// a session key and a menu key equivalent would take Esc from the open menu). The five chrome ids have no row. The
/// notch's tools in the status menu run the same settings and actions as More.
@Suite @MainActor struct NotchMenuParityTests {
    typealias Dictation = StatusItemController.Dictation

    static let chords = ShortcutLookup.fixed(menuKeys: [
        .toggleDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
        .pauseDictation: MenuKeyEquivalent(keyEquivalent: "p", modifierMask: [.control, .shift]),
        .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
        .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
        .undoAIEdit: MenuKeyEquivalent(keyEquivalent: "z", modifierMask: [.control, .shift, .command]),
        .openDictations: MenuKeyEquivalent(keyEquivalent: "d", modifierMask: [.control, .shift, .command]),
        .showHaloControls: MenuKeyEquivalent(keyEquivalent: "n", modifierMask: [.control, .shift, .command]),
        .hideWhilePresenting: MenuKeyEquivalent(keyEquivalent: "h", modifierMask: [.control, .shift, .command]),
    ])

    /// Recording fakes for the menu's tools.
    @MainActor final class FakeTools {
        var calls: [String] = []
        var cleanUp = true
        var aiEdit: Bool? = false
        let session = UUID()
        var controlsAvailable = true
        var hide: CaptureHideState = .shown

        var tools: StatusItemController.Tools {
            StatusItemController.Tools(
                microphone: { Self.submenu("Microphone", ["Automatic"]) },
                language: { Self.submenu("Language", ["English", "German"]) },
                listeningMode: { Self.submenu("Listening Mode", ["Hold to talk, double-tap to lock"]) },
                cleanUp: { [unowned self] in self.cleanUp },
                toggleCleanUp: { [unowned self] in
                    self.cleanUp.toggle()
                    self.calls.append("cleanUp")
                },
                aiEdit: { [unowned self] in
                    self.aiEdit.map { undone in
                        NotchTools.AIEditCommand(
                            session: self.session, undone: undone,
                            title: DialCatalog.menuTitle(.undoAIEdit, aiEditUndone: undone)!)
                    }
                },
                toggleAIEdit: { [unowned self] _ in self.calls.append("aiEdit") },
                openDictations: { [unowned self] in self.calls.append("openDictations") },
                showControlsAvailable: { [unowned self] in self.controlsAvailable },
                showControls: { [unowned self] in self.calls.append("showControls") },
                hideState: { [unowned self] in self.hide },
                setHideState: { [unowned self] in
                    self.hide = $0
                    self.calls.append("hide \($0)")
                })
        }

        static func submenu(_ title: String, _ rows: [String]) -> NSMenu {
            let menu = NSMenu(title: title)
            for row in rows { menu.addItem(NSMenuItem(title: row, action: nil, keyEquivalent: "")) }
            return menu
        }
    }

    static func menu(_ dictation: Dictation, tools: FakeTools = FakeTools()) -> StatusItemController.Menu {
        let menu = StatusItemController.Menu()
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false })
        menu.tools = tools.tools
        menu.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: StatusItemController.Content.make(dictation), shortcuts: chords)
        menu.refreshTools(withSubmenus: true)
        return menu
    }

    static let transcript = LastTranscript(
        text: "Send it.", rawText: "um send it", language: .en, time: Date(), cancelled: false, sessionID: UUID())

    /// The item's chord, as `DictationShortcuts.apply` sets it.
    static func chord(_ item: NSMenuItem) -> MenuKeyEquivalent? {
        item.keyEquivalent.isEmpty
            ? nil : MenuKeyEquivalent(keyEquivalent: item.keyEquivalent, modifierMask: item.keyEquivalentModifierMask)
    }

    @Test func theTenParityRowsMatchTheTable() {
        let session = UUID()
        let idle = Self.menu(Dictation(transcript: Self.transcript))
        let listening = Self.menu(Dictation(state: .listening(.handsFree, sessionID: session)))
        let paused = Self.menu(Dictation(state: .paused(.toggle, sessionID: session)))
        let undone = FakeTools()
        undone.aiEdit = true
        let redo = Self.menu(Dictation(transcript: Self.transcript), tools: undone)

        // (id, item, the named shortcut, or nil for none)
        let rows: [(DialControlID, NSMenuItem, ShortcutAction?)] = [
            (.start, idle.dictationItem, .toggleDictation),
            (.insert, listening.dictationItem, .toggleDictation),
            (.pause, listening.pauseItem, .pauseDictation),
            (.cancel, listening.cancelItem, nil),
            (.paste, idle.pasteItem, .pasteLastTranscript),
            (.copy, idle.copyItem, .copyLastTranscript),
            (.pasteSpoken, idle.pasteSpokenItem, nil),
            (.undoAIEdit, idle.aiEditItem, .undoAIEdit),
            (.dictations, idle.dictationsItem, .openDictations),
            (.microphone, idle.microphoneItem, nil),
        ]
        for (id, item, shortcut) in rows {
            #expect(item.title == DialCatalog.menuTitle(id), "\(id)")
            #expect(!item.isHidden, "\(id) is hidden")
            switch id {
            case .pasteSpoken:
                // The Option alternate of Paste Last Transcript: Paste's key with Option added, no shortcut of its own.
                #expect(item.isAlternate)
                #expect(item.keyEquivalent == idle.pasteItem.keyEquivalent)
                #expect(item.keyEquivalentModifierMask == [.control, .command, .option])
            case .cancel:
                // Menus list their shortcuts (add-onboarding-shortcuts D13); Esc also stays a session key.
                #expect(item.keyEquivalent == KeyChord.escape)
                #expect(item.keyEquivalentModifierMask == [])
            case .microphone:
                #expect(item.keyEquivalent.isEmpty)
                #expect(item.submenu?.title == "Microphone")
            default:
                #expect(Self.chord(item) == shortcut.flatMap { Self.chords.menuKey($0) }, "\(id)")
            }
        }
        #expect(paused.pauseItem.title == DialCatalog.menuTitle(.pause, paused: true))
        #expect(redo.aiEditItem.title == DialCatalog.menuTitle(.undoAIEdit, aiEditUndone: true))
        // The chrome ids are not in the table.
        for exempt: DialControlID in [.more, .close, .noticeAction, .statusFigure, .recent] {
            #expect(DialCatalog.menuTitle(exempt) == nil)
        }
    }

    /// The meeting dial's controls and the status menu's meeting rows share their words (add-notch-meetings D8,
    /// D9): Record Meeting at rest, Stop Recording Meeting, Pause or Resume Meeting and Open Meeting while open.
    @Test func theMeetingRowsMatchTheDial() {
        typealias Meeting = StatusItemController.Meeting
        let idle = StatusItemTests.menu(Dictation(engine: .ultra))
        #expect(idle.recordItem.title == DialCatalog.menuTitle(.recordMeeting))
        #expect(!idle.recordItem.isHidden)
        let recording = StatusItemTests.menu(
            Dictation(engine: .ultra), meeting: Meeting(activity: .recording("m1"), elapsedMilliseconds: 1_000))
        #expect(recording.recordItem.title == DialCatalog.menuTitle(.recordMeeting, meetingOpen: true))
        #expect(recording.meetingPauseItem.title == DialCatalog.menuTitle(.pauseMeeting))
        #expect(recording.openMeetingItem.title == DialCatalog.menuTitle(.openMeeting))
        #expect(!recording.openMeetingItem.isHidden)
        #expect(recording.markItem.title == DialCatalog.menuTitle(.markMoment))
        #expect(!recording.markItem.isHidden)
        #expect(recording.captionsItem.title == DialCatalog.menuTitle(.captions))
        #expect(!recording.captionsItem.isHidden)
        let captioned = StatusItemTests.menu(
            Dictation(engine: .ultra), meeting: Meeting(activity: .recording("m1"), captionsOn: true))
        #expect(captioned.captionsItem.title == DialCatalog.menuTitle(.captions, captionsOn: true))
        let paused = StatusItemTests.menu(Dictation(engine: .ultra), meeting: Meeting(activity: .paused("m1")))
        #expect(paused.meetingPauseItem.title == DialCatalog.menuTitle(.pauseMeeting, paused: true))
        let offered = StatusItemTests.menu(Dictation(engine: .ultra), meeting: Meeting(offerAppName: "Zoom"))
        #expect(offered.offerItem.title == DialCatalog.recordOfferTitle(appName: "Zoom"))
    }

    /// Quick Ask's dial control and the menu's Ask Halo… row are one parity pair (add-ask D22, D40); the menu shows
    /// the chord only while Quick Ask's shortcut is registered.
    @Test func quickAskRowMatchesTheDialControl() throws {
        let menu = Self.menu(Dictation())
        menu.installQuickAsk(
            shortcut: nil, lookup: .fixed(),
            actions: .init(summon: {}, continueChat: { nil }, openChat: { _ in }, openAsk: {}))
        let item = try #require(menu.quickAskItem)
        #expect(item.title == DialCatalog.menuTitle(.quickAsk))
        #expect(!item.isHidden)
        #expect(item.keyEquivalent.isEmpty)
    }

    @Test func theMenuCarriesTheNotchsToolsAndNoMeetingRow() {
        let menu = Self.menu(Dictation(engine: .ultra))
        let titles = StatusItemTests.titles(menu)
        #expect(
            titles == [
                "Start Dictation", "Paste Last Transcript", "Copy Last Transcript", "Teach Halo the Selected Word",
                "Undo AI Edit", "-", "Open Dictations", "Microphone", "Language", "Clean Up Dictation",
                "Listening Mode", "-",
                "Show Halo Controls", "Hide While Presenting", "Hide Halo", "Parakeet Ultra · On this Mac",
            ] + StatusItemTests.tail)
        #expect(!titles.contains("Record a meeting"))
        #expect(!titles.contains("Choose how Halo listens"))
        #expect(menu.languageItem.submenu?.item(withTitle: "German") != nil)
        #expect(menu.listeningItem.submenu?.title == "Listening Mode")
        #expect(menu.hideItem.submenu?.items.map(\.title) == ["For 1 Hour", "Until Halo Relaunches"])
        #expect(Self.chord(menu.controlsItem) == Self.chords.menuKey(.showHaloControls))
        #expect(Self.chord(menu.presentingItem) == Self.chords.menuKey(.hideWhilePresenting))
        #expect(menu.cleanUpItem.state == .on)
        #expect(menu.presentingItem.state == .off)
    }

    @Test func theToolRowsRunTheirActions() throws {
        let tools = FakeTools()
        let menu = Self.menu(Dictation(transcript: Self.transcript), tools: tools)
        func run(_ item: NSMenuItem, in menu: NSMenu) {
            menu.performActionForItem(at: menu.index(of: item))
        }
        for item in [menu.cleanUpItem, menu.aiEditItem, menu.dictationsItem, menu.controlsItem, menu.presentingItem] {
            run(item, in: menu.menu)
        }
        #expect(tools.calls == ["cleanUp", "aiEdit", "openDictations", "showControls", "hide hiddenWhilePresenting"])
        menu.refreshTools()
        #expect(menu.cleanUpItem.state == .off)
        #expect(menu.presentingItem.state == .on)
        // Hide Halo ▸ For 1 Hour, then the row offers Show Halo.
        tools.calls = []
        tools.hide = .shown
        menu.refreshTools()
        let hide = try #require(menu.hideItem.submenu)
        hide.performActionForItem(at: hide.indexOfItem(withTitle: "For 1 Hour"))
        #expect(tools.calls == ["hide hiddenForOneHour"])
        menu.refreshTools()
        #expect(menu.hideItem.title == "Show Halo")
        #expect(menu.hideItem.submenu == nil)
        run(menu.hideItem, in: menu.menu)
        #expect(tools.hide == .shown)
    }

    @Test func rowsThatCannotActNowAreHidden() {
        let tools = FakeTools()
        tools.aiEdit = nil
        tools.controlsAvailable = false
        let menu = Self.menu(Dictation(), tools: tools)
        #expect(menu.aiEditItem.isHidden)
        #expect(menu.controlsItem.isHidden)
        // Without the dictation pipeline (a test host) no tool row shows.
        let bare = StatusItemController.Menu()
        bare.tools = tools.tools
        bare.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: StatusItemController.Content(), shortcuts: .fixed())
        #expect(StatusItemTests.titles(bare) == StatusItemTests.tail)
    }
}
