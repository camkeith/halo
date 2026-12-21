#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import Testing

    @testable import Halo

    /// Audit round 3 (run role). With the status item hidden, the notch's More appends copies of the status menu's
    /// rows (`NotchTools.appendStatusMenu`). A copy keeps the title it was made with and lives in More, not in the
    /// status menu, so the status menu's open-menu freeze never covers it. Each copy must still act only in the state
    /// its title names (add-notch-meetings D8, D9). The last two tests pin the open-menu freeze itself.
    @MainActor @Suite struct StatusMenuCopyAttackTests {
        typealias Content = StatusItemController.Content
        typealias Dictation = StatusItemController.Dictation
        typealias Meeting = StatusItemController.Meeting

        @MainActor final class Sent {
            var calls: [String] = []
        }

        private static func actions(_ sent: Sent, live: Bool = true) -> StatusItemController.Actions {
            var actions = StatusItemController.Actions(
                start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false })
            actions.openMeeting = { sent.calls.append("open") }
            actions.startMeeting = { sent.calls.append("start") }
            actions.stopMeeting = {
                sent.calls.append("stop")
                return live
            }
            actions.pauseMeeting = { sent.calls.append("pause") }
            actions.resumeMeeting = { sent.calls.append("resume") }
            actions.recordOfferedCall = { pid, app in sent.calls.append("offer \(pid.map(String.init) ?? "-") \(app)") }
            return actions
        }

        private static func menu(_ sent: Sent) -> StatusItemController.Menu {
            let menu = StatusItemController.Menu()
            menu.actions = actions(sent)
            return menu
        }

        private static func show(_ menu: StatusItemController.Menu, _ meeting: Meeting) {
            menu.update(
                layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
                content: Content.make(Dictation(), meeting: meeting), shortcuts: .fixed())
        }

        /// What `NotchTools.appendStatusMenu` puts in More.
        private static func copy(_ item: NSMenuItem) throws -> NSMenuItem {
            try #require(item.copy() as? NSMenuItem)
        }

        private static func click(_ item: NSMenuItem) {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }

        /// The meeting stops on its own (15 minutes of silence, the call ends) while More is open with the copied
        /// Stop Recording Meeting: a click on it must not start a new meeting.
        @Test func aCopiedStopRowNeverStartsAMeeting() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(activity: .recording("m1")))
            let copy = try Self.copy(menu.recordItem)
            #expect(copy.title == "Stop Recording Meeting")
            Self.show(menu, Meeting(activity: .processing("m1")))
            #expect(copy.title == "Stop Recording Meeting", "the copy keeps the title it was made with")
            Self.click(copy)
            #expect(!sent.calls.contains("start"), "a row that says Stop never starts a meeting")
        }

        /// The offered call changes from Zoom to Teams while More is open with the copied "Record Zoom call": a click
        /// on it must not record Teams (the round 1 B3 attack, through More).
        @Test func aCopiedOfferRowNeverRecordsAnotherCall() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(offerAppName: "Zoom", offerPID: 900))
            let copy = try Self.copy(menu.offerItem)
            #expect(copy.title == DialCatalog.recordOfferTitle(appName: "Zoom"))
            Self.show(menu, Meeting(offerAppName: "Teams", offerPID: 901))
            Self.click(copy)
            #expect(!sent.calls.contains { $0.hasSuffix("Teams") }, "a row that names Zoom never records Teams")
        }

        /// The meeting is paused elsewhere while More is open with the copied Pause Meeting: a click must not resume.
        @Test func aCopiedPauseRowNeverResumes() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(activity: .recording("m1")))
            let copy = try Self.copy(menu.meetingPauseItem)
            #expect(copy.title == "Pause Meeting")
            Self.show(menu, Meeting(activity: .paused("m1")))
            Self.click(copy)
            #expect(!sent.calls.contains("resume"), "a row that says Pause never resumes")
        }

        /// Audit round 4: a meeting starts elsewhere while More shows the copied Record Meeting. A click on it asks to
        /// start (the coordinator ignores it while a meeting records) and never stops the new meeting.
        @Test func aCopiedRecordRowNeverStops() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting())
            let copy = try Self.copy(menu.recordItem)
            #expect(copy.title == "Record Meeting")
            Self.show(menu, Meeting(activity: .recording("m1")))
            Self.click(copy)
            #expect(sent.calls == ["start"])
        }

        /// Audit round 4: the meeting resumes elsewhere while More shows the copied Resume Meeting: a click resumes
        /// (a no-op) and never pauses.
        @Test func aCopiedResumeRowNeverPauses() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(activity: .paused("m1")))
            let copy = try Self.copy(menu.meetingPauseItem)
            Self.show(menu, Meeting(activity: .recording("m1")))
            Self.click(copy)
            #expect(sent.calls == ["resume"])
        }

        /// Audit round 4: the offer goes away and a meeting starts while More shows the copied "Record Zoom call": a
        /// click names only its own call (the coordinator then records nothing), never Stop or Start.
        @Test func aCopiedOfferRowAfterTheOfferWentAwayNamesOnlyItsCall() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(offerAppName: "Zoom", offerPID: 900))
            let copy = try Self.copy(menu.offerItem)
            Self.show(menu, Meeting(activity: .recording("m1")))
            #expect(menu.offerItem.isHidden)
            Self.click(copy)
            #expect(sent.calls == ["offer 900 Zoom"])
        }

        /// Audit round 4: a copy keeps its own intent while the original follows the live state once the status menu
        /// is closed. Each acts as its own title says.
        @Test func theOriginalAndItsCopyEachActAsTheirTitlesSay() throws {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(activity: .recording("m1")))
            let copy = try Self.copy(menu.recordItem)
            Self.show(menu, Meeting())
            #expect(menu.recordItem.title == "Record Meeting")
            #expect(copy.title == "Stop Recording Meeting")
            Self.click(menu.recordItem)
            Self.click(copy)
            #expect(sent.calls == ["start", "stop"])
        }

        /// Audit round 4: rows with nothing to act on carry no intent, so a stray action (or a copy of a hidden row)
        /// sends nothing.
        @Test func hiddenMeetingRowsCarryNoIntent() {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting())
            #expect(menu.meetingPauseItem.representedObject == nil)
            #expect(menu.openMeetingItem.representedObject == nil)
            #expect(menu.offerItem.representedObject == nil)
            for item in [menu.meetingPauseItem, menu.openMeetingItem, menu.offerItem] { Self.click(item) }
            #expect(sent.calls.isEmpty)
        }

        /// The status menu stays open across an auto-stop and a new meeting: its frozen Stop sends a stop (the new
        /// meeting is the one recording now, and the header's live timer names it) and never a start; once closed,
        /// the items catch up.
        @Test func anOpenMenuAcrossAnAutoStopAndANewMeetingNeverStarts() {
            let sent = Sent()
            let menu = Self.menu(sent)
            Self.show(menu, Meeting(activity: .recording("m1"), elapsedMilliseconds: 60_000))
            menu.isOpen = true
            Self.show(menu, Meeting(activity: .processing("m1")))
            Self.show(menu, Meeting(activity: .recording("m2"), elapsedMilliseconds: 1_000))
            #expect(menu.meetingHeaderItem.title == "Recording 0:00:01")
            Self.click(menu.recordItem)
            #expect(sent.calls == ["stop"])
            menu.isOpen = false
            Self.show(menu, Meeting(activity: .processing("m2")))
            #expect(menu.recordItem.title == "Record Meeting")
        }

        /// AppKit sends the chosen item's action after `menuDidClose`: the items catch up only on the next turn, so
        /// the action still sees what the item showed.
        @Test func theItemsCatchUpOnlyAfterTheClosingClick() async {
            let sent = Sent()
            let status = StatusItemController(openWindow: {}, openOnboarding: {}, openDiagnostics: {}, menuWillShow: {})
            status.attach(Self.actions(sent, live: false), shortcuts: .fixed())
            status.update(dictation: Dictation(), meeting: Meeting(activity: .recording("m1")))
            status.menuWillOpen(status.menu.menu)
            status.update(dictation: Dictation(), meeting: Meeting(activity: .processing("m1")))
            #expect(status.menu.recordItem.title == "Stop Recording Meeting")
            status.menuDidClose(status.menu.menu)
            Self.click(status.menu.recordItem)
            #expect(sent.calls == ["stop"], "the closing click acts on what the item showed")
            for _ in 0..<50 where status.menu.isOpen { await Task.yield() }
            #expect(!status.menu.isOpen)
            #expect(status.menu.recordItem.title == "Record Meeting")
        }

        /// A reopen before the close's catch-up ran shows the current meeting at once, and that late catch-up does
        /// not unfreeze the reopened menu's items.
        @Test func aReopenBeforeTheCatchUpShowsTheCurrentMeetingAndStaysFrozen() async {
            let sent = Sent()
            let status = StatusItemController(openWindow: {}, openOnboarding: {}, openDiagnostics: {}, menuWillShow: {})
            status.attach(Self.actions(sent, live: false), shortcuts: .fixed())
            status.update(dictation: Dictation(), meeting: Meeting(activity: .recording("m1")))
            status.menuNeedsUpdate(status.menu.menu)
            status.menuWillOpen(status.menu.menu)
            status.update(dictation: Dictation(), meeting: Meeting(activity: .processing("m1")))
            #expect(status.menu.recordItem.title == "Stop Recording Meeting")
            status.menuDidClose(status.menu.menu)

            status.menuNeedsUpdate(status.menu.menu)
            #expect(status.menu.recordItem.title == "Record Meeting", "the reopened menu shows the stopped meeting")
            status.menuWillOpen(status.menu.menu)
            status.update(dictation: Dictation(), meeting: Meeting(activity: .recording("m2")))
            status.menuNeedsUpdate(status.menu.menu)
            #expect(status.menu.recordItem.title == "Record Meeting", "an update while tracking keeps the items frozen")
            for _ in 0..<50 { await Task.yield() }
            #expect(status.menu.isOpen, "the first close's catch-up does not reach the reopened menu")
            #expect(status.menu.recordItem.title == "Record Meeting")
            Self.click(status.menu.recordItem)
            #expect(sent.calls == ["start"], "the reopened menu's Record acts as it showed")
            status.menuDidClose(status.menu.menu)
        }
    }
#endif
