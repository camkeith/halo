import HaloUI
import Testing

/// The Privacy pane's "Dictation history" section and the Advanced fineness switch (add-dictation-history D5, D6).
@Suite struct PrivacySettingsViewStateTests {
    private typealias S = PrivacySettingsViewState

    @Test func optionsAreOrderedShortestToLongestWithTheSynthesisDefaults() {
        #expect(S.keepOptions.map(\.title) == ["24 hours", "7 days", "30 days", "Forever", "Don't keep"])
        #expect(
            S.audioOptions.map(\.title) == [
                "Until transcribed", "24 hours", "7 days", "30 days", "Same as dictations",
            ])
        #expect(S.defaultKeep == "thirtyDays")
        #expect(S.defaultAudio == "sevenDays")
        #expect(S.History.defaults.keep == "thirtyDays")
        #expect(S.History.defaults.audio == "sevenDays")
        #expect(S.History.defaults.confirmation == nil)
        let state = S(permissions: [], hotkeyLine: nil)
        #expect(state.history == .defaults)
        #expect(state.shownAudioOptions.map(\.id) == S.audioOptions.map(\.id))
    }

    @Test func theAudioPickerShowsOnlyTheGivenChoicesInOrder() {
        let history = S.History(
            keep: "oneDay", audio: "sameAsDictations", audioChoices: ["sameAsDictations", "untilTranscribed"])
        let state = S(permissions: [], hotkeyLine: nil, history: history)
        #expect(state.shownAudioOptions.map(\.title) == ["Until transcribed", "Same as dictations"])
    }

    @MainActor @Test func copyMatchesTheDesign() {
        #expect(S.historyTitle == "Dictation history")
        #expect(S.keepTitle == "Keep dictations")
        #expect(S.audioTitle == "Keep dictation audio")
        #expect(
            S.historyFooter
                == "Encrypted on this Mac. Deleted dictations wait in Trash for 30 days; erasing removes the text, "
                + "its index and its audio key.")
        #expect(S.movedToTrash(12) == "Moved 12 dictations to Trash. Halo erases them in 30 days.")
        #expect(S.movedToTrash(1) == "Moved 1 dictation to Trash. Halo erases it in 30 days.")
        #expect(S.deleteAllMoveToTrash == "Move to Trash" && S.deleteAllErase == "Erase Immediately")
        #expect(S.deleteAllTitle == "Delete All Dictations…")
        #expect(S.shortenDictations(count: 12, window: "7 days") == "Delete 12 dictations older than 7 days now?")
        #expect(S.shortenDictations(count: 1, window: "24 hours") == "Delete 1 dictation older than 24 hours now?")
        #expect(
            S.shortenAudio(count: 12, window: "24 hours")
                == "Delete the audio of 12 dictations older than 24 hours now? The text stays.")
        #expect(
            S.shortenAudioUntilTranscribed(count: 3)
                == "Delete the audio of 3 transcribed dictations now? The text stays.")
        #expect(
            S.shortenDictationsAndAudio(count: 3, window: "30 days", audioCount: 5, audioWindow: "7 days")
                == "Delete 3 dictations older than 30 days, and the audio of 5 more older than 7 days, now? "
                + "The text of those 5 stays.")
        #expect(
            S.shortenDictationsAndAudio(count: 1, window: "30 days", audioCount: 1, audioWindow: "7 days")
                == "Delete 1 dictation older than 30 days, and the audio of 1 more older than 7 days, now? "
                + "The text of that one stays.")
        #expect(S.resetSettingsConfirm.hasSuffix("Halo asks before deleting any dictation or its audio."))
        #expect(AdvancedSettingsView.resetConfirm.hasSuffix("Halo asks before deleting any dictation or its audio."))
        #expect(AdvancedSettingsView.finenessTitle == "Show how much Halo changed")
        #expect(
            AdvancedSettingsView.finenessLine == "Shows \"96% your words, 4% cleaned up\" under each dictation.")
        #expect(AdvancedSettingsViewState().showFineness)
        // Copy Report confirms on its own button, as in Diagnostics (issue #181).
        #expect(AdvancedSettingsViewState().copyReportTitle == "Copy Report")
        #expect(AdvancedSettingsViewState(reportCopied: true).copyReportTitle == "Copied")
        let copy = [
            S.historyTitle, S.keepTitle, S.audioTitle, S.historyFooter, S.deleteAllTitle, S.deleteAllConfirm,
            S.shortenConfirmTitle, AdvancedSettingsView.finenessTitle, AdvancedSettingsView.finenessLine,
        ]
        for line in copy {
            #expect(!line.contains("\u{2014}"))
            #expect(!line.localizedStandardContains("TODO"))
        }
    }

    /// add-graph-view D5: the row restates the policy, says that a reset keeps the old positions, and offers Undo only
    /// while there is something to undo.
    @Test func theGraphRowNeverReadsAsErasure() {
        #expect(S(permissions: [], hotkeyLine: nil).graph == nil)
        #expect(S.graphLine.contains("The positions you pin in the Graph and the views you save"))
        #expect(S.resetGraphConfirm.contains("keeps the old positions in your library so that you can undo this"))
        for text in [S.graphLine, S.resetGraphTitle, S.resetGraphConfirmTitle, S.resetGraphConfirm] {
            for word in ["delete", "erase", "remove"] { #expect(!text.lowercased().contains(word)) }
        }
        #expect(S.GraphPositions(canReset: true).words == nil)
        let expected: [(S.GraphPositions.Outcome, String, undo: Bool, attention: Bool)] = [
            (.unpinned(0), "No positions were pinned.", false, false),
            (.unpinned(1), "Unpinned 1 position.", true, false),
            (.unpinned(12), "Unpinned 12 positions.", true, false),
            (.undone, "The pinned positions are back.", false, false),
            (.failed, "Couldn't reset the pinned positions. They are unchanged.", false, true),
            (.undoFailed, "Couldn't put the pinned positions back.", false, true),
        ]
        for (outcome, words, undo, attention) in expected {
            let state = S.GraphPositions(canReset: true, outcome: outcome)
            #expect(state.words == words)
            #expect(state.canUndo == undo)
            #expect(state.needsAttention == attention)
        }
    }
}
