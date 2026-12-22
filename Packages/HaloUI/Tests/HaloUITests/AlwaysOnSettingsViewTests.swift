import HaloUI
import Testing

/// Settings › Always-on (add-always-on D11, task 5.7). The pane is values only, so every row is checked here.
@MainActor
struct AlwaysOnSettingsViewTests {
    private typealias S = AlwaysOnSettingsViewState

    @Test func defaultsAreOffWithTheD9Windows() {
        let state = S()
        #expect(!state.isOn)
        #expect(state.stateLine == nil)
        #expect(state.offer == nil)
        #expect(state.textRetention == "ninetyDays")
        #expect(state.audioRetention == "oneDay")
        #expect(!state.canDeleteAll)
    }

    /// The pane no longer says that this build does not record (task 6.3's grep).
    @Test func noLineSaysHaloDoesNotRecordInTheBackground() {
        let lines = [
            S.switchFooter, S.keepingFooter, S.policyLine, S.deleteAllConfirm, S.switchTitle,
        ]
        for line in lines {
            #expect(!line.localizedStandardContains("does not record in the background"), "\(line)")
        }
    }

    @Test func windowsAreOrderedShortestToLongest() {
        #expect(S.textOptions.map(\.id) == ["thirtyDays", "ninetyDays", "oneYear", "forever"])
        #expect(S.textOptions.map(\.title) == ["30 days", "90 days", "1 year", "Forever"])
        #expect(S.audioOptions.map(\.id) == ["oneHour", "sixHours", "oneDay", "threeDays", "sevenDays"])
        #expect(S.audioOptions.map(\.title) == ["1 hour", "6 hours", "24 hours", "3 days", "7 days"])
    }

    @Test func shorteningQuestionsNameTheCountAndWindow() {
        #expect(S.shortenText(count: 3, window: "30 days") == "Delete the words of 3 conversations older than 30 days now? This can't be undone.")
        #expect(S.shortenText(count: 1, window: "30 days").contains("1 conversation older"))
        #expect(S.shortenAudio(count: 2, window: "1 hour") == "Delete the audio of 2 conversations older than 1 hour now? The words stay.")
        #expect(S.shortenAudio(count: 1, window: "1 hour").contains("1 conversation older"))
    }

    /// The words of the item are "conversation", never meeting or call (D10).
    @Test func everyLineSaysConversationNotMeeting() {
        let lines = [S.deleteAllTitle, S.deleteAllConfirmTitle, S.deleteAllFailedLine, S.keepingFooter]
        for line in lines {
            #expect(!line.localizedStandardContains("meeting"), "\(line)")
        }
        #expect(S.deleteAllTitle == "Delete All Conversations…")
        // The one sentence that names the other kinds says they are untouched.
        #expect(S.deleteAllConfirm.contains("Dictations, meetings and notes stay."))
    }

    @Test func noEmDashInAnyLine() {
        let lines =
            [
                S.recordingTitle, S.switchTitle, S.switchFooter, S.recordingLine, S.resumeTitle, S.shortcutsTitle,
                S.toggleShortcutTitle, S.pauseShortcutTitle, S.keepingTitle, S.keepTextTitle, S.keepAudioTitle,
                S.keepingFooter, S.spaceUsedTitle, S.deleteAllTitle, S.deleteAllConfirmTitle, S.deleteAllConfirm,
                S.deleteAllMoveToTrash, S.deleteAllErase, S.deleteAllFailedLine, S.shortenConfirmTitle,
                S.privacyTitle, S.policyTitle, S.policyLine,
            ] + S.textOptions.map(\.title) + S.audioOptions.map(\.title)
        for line in lines { #expect(!line.contains("\u{2014}"), "\(line)") }
    }

    @Test func actionsDefaultToDoingNothing() {
        let actions = AlwaysOnSettingsActions()
        actions.setOn(true)
        actions.resume()
        actions.setTextRetention("forever")
        actions.setAudioRetention("oneHour")
        actions.confirmShorterWindow()
        actions.cancelShorterWindow()
        actions.deleteAll()
        actions.eraseAll()
        actions.openPolicy()
    }

    @Test func pausedStateCarriesItsWordsAndOffer() {
        let state = S(isOn: true, stateLine: "Paused during your meeting", offer: .waits)
        #expect(state.isOn)
        #expect(state.offer == .waits)
        let owner = S(isOn: true, stateLine: "Paused", offer: .resume)
        #expect(owner.offer == .resume)
    }
}
