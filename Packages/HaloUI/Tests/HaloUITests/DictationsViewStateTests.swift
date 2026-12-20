import Foundation
import Testing

@testable import HaloUI

@Suite struct DictationsViewStateTests {
    private static let gmt = TimeZone(secondsFromGMT: 0)!
    private static let gb = Locale(identifier: "en_GB")
    private static let us = Locale(identifier: "en_US")
    /// Thursday 3 December 2026, 14:02:00 UTC.
    private static let at1402 = Date(timeIntervalSince1970: 1_796_306_520)
    private static let clockGB = DictationsClock(now: at1402.addingTimeInterval(3_600), locale: gb, timeZone: gmt)
    private static let clockUS = DictationsClock(now: at1402.addingTimeInterval(3_600), locale: us, timeZone: gmt)
    private static let ultra = DictationEngineOption(id: "ultra", name: "Parakeet Ultra")
    private static let v2 = DictationEngineOption(id: "parakeetV2", name: "Parakeet TDT v2")
    private static let apple = DictationEngineOption(id: "apple", name: "Apple Speech")
    private static let cleaned = DictationFineness(
        perMille: 962, line: "96% your words, 4% cleaned up", compactLine: "96% your words", popover: "fineness 962")
    private static let unchanged = DictationFineness(
        perMille: 1000, line: "100% your words", compactLine: nil, popover: "fineness 1000")

    private func row(
        _ id: String, _ date: Date, preview: String = "send the report today",
        outcome: DictationItemOutcome? = .inserted,
        status: DictationItemStatus = .done, recovered: Bool = false, fineness: DictationFineness? = nil,
        canPlay: Bool = true, retry: [DictationEngineOption] = [], aiEditUndone: Bool? = nil
    ) -> DictationRowInput {
        DictationRowInput(
            id: id, createdAt: date, preview: preview, appName: "Notes", audioMilliseconds: 12_000, status: status,
            outcome: outcome, recovered: recovered, fineness: fineness, canPlay: canPlay, retryEngines: retry,
            aiEditUndone: aiEditUndone)
    }

    private func detail(
        raw: String = "send the report today", cleaned: String? = nil, undone: Bool = false,
        status: DictationItemStatus = .done, outcome: DictationItemOutcome? = .inserted, recovered: Bool = false,
        audio: DictationAudio = .available, retry: [DictationEngineOption] = [], previous: String? = nil,
        fineness: DictationFineness? = unchanged, transcription: DictationTranscription = .idle,
        isPlaying: Bool = false, last: Bool = false
    ) -> DictationDetailInput {
        DictationDetailInput(
            id: "a", createdAt: Self.at1402, rawText: raw, cleanedText: cleaned, aiEditUndone: undone, status: status,
            outcome: outcome, recovered: recovered, appName: "Notes", audioMilliseconds: 12_000, language: "English",
            engine: "Parakeet Ultra", decodeMilliseconds: 210, fineness: fineness, previousEngine: previous,
            audio: audio, retryEngines: retry, isLastTranscript: last, isPlaying: isPlaying, playbackPosition: 4.2,
            transcription: transcription)
    }

    private func detailState(
        _ input: DictationDetailInput, clock: DictationsClock = clockGB, showFineness: Bool = true
    ) -> DictationDetailState {
        DictationsViewState.detail(input, showFineness: showFineness, clock: clock)
    }

    private func rowState(_ input: DictationRowInput, showFineness: Bool = true) -> DictationRowState {
        DictationsViewState.row(input, showFineness: showFineness, clock: Self.clockGB)
    }

    // MARK: Grouping and formats

    @Test func groupsByDayNewestFirstWithTodayAndYesterday() {
        let rows = [
            row("y", Self.at1402.addingTimeInterval(-86_400)),
            row("t1", Self.at1402.addingTimeInterval(-60)),
            row("t2", Self.at1402),
        ]
        let state = DictationsViewState.build(rows: rows, selection: nil, detail: nil, clock: Self.clockGB)
        #expect(state.sections.map(\.title) == ["Today", "Yesterday"])
        #expect(state.sections[0].rows.map(\.id) == ["t2", "t1"])
        #expect(state.sections[1].rows.map(\.id) == ["y"])
        #expect(state.orderedIDs == ["t2", "t1", "y"])
        #expect(state.emptyKind == .none)
    }

    @Test func sameSecondFieldChangeKeepsTheConfirmedPairTogether() {
        let group = UUID()
        var a1 = row("a", Self.at1402.addingTimeInterval(-0.1))
        var a2 = row("z", Self.at1402.addingTimeInterval(0.1))
        let other = row("b", Self.at1402.addingTimeInterval(0.8))
        a1.fieldGroupID = group
        a2.fieldGroupID = group
        let state = DictationsViewState.build(rows: [a2, a1, other], selection: nil, detail: nil, clock: Self.clockGB)
        #expect(state.orderedIDs == ["b", "z", "a"])
        #expect(state.sections[0].fieldGroupPositions.map { $0?.ordinal } == [nil, 1, 2])
    }

    @Test func fieldRulesFollowVisibleNeighborsWithoutReplacingRows() {
        let a = UUID()
        let b = UUID()
        let now = Self.at1402
        func member(_ id: String, _ offset: Double, _ group: UUID?) -> DictationRowInput {
            DictationRowInput(id: id, createdAt: now.addingTimeInterval(offset), preview: id, fieldGroupID: group)
        }
        let rows = [
            member("older", -86_400, a), member("last", 0, a), member("other", 1, b),
            member("a", 2, a), member("b", 2, a), member("c", 2, a), row("legacy", now.addingTimeInterval(3)),
        ]
        let state = DictationsViewState.build(rows: rows, selection: "b", detail: nil, clock: Self.clockGB)
        let today = state.sections[0]
        #expect(state.orderedIDs == ["legacy", "c", "b", "a", "other", "last", "older"])
        #expect(today.fieldGroupPositions.map { $0?.ordinal } == [nil, 1, 2, 3, nil, nil])
        #expect(
            today.fieldGroupPositions[2]?.accessibilityLabel(for: today.rows[2])
                == "\(today.rows[2].accessibilityLabel), same text box, 2 of 3")
        #expect(state.sections[1].fieldGroupPositions == [nil])
        #expect(state.selection == "b")
        #expect(state.neighbor(of: "b", offset: 1) == "a")
        #expect(today.rows[2].menu.contains(.copy))
        #expect(today.rows[2].menu.contains(.play))

        let afterDeletingTwo = DictationsViewState.build(
            rows: rows.filter { $0.id != "b" && $0.id != "c" }, selection: "a", detail: nil, clock: Self.clockGB)
        #expect(afterDeletingTwo.sections[0].fieldGroupPositions[1] == nil)
    }

    @Test func aLensClipsBothEndsOfAFieldRule() {
        let group = UUID()
        let rows = (0..<4).map {
            DictationRowInput(
                id: String($0), createdAt: Self.at1402.addingTimeInterval(Double($0)), preview: "draft",
                fieldGroupID: group)
        }
        let state = DictationsViewState.build(rows: rows, selection: "0", detail: nil, clock: Self.clockGB)
        let start = Self.at1402.addingTimeInterval(1)
        let pair = state.within(DateInterval(start: start, duration: 2))
        #expect(pair.orderedIDs == ["2", "1"])
        #expect(pair.selection == nil)
        let day = pair.sections[0]
        #expect(day.fieldGroupPositions.map { $0?.ordinal } == [1, 2])
        for (index, row) in day.rows.enumerated() {
            #expect(
                day.fieldGroupPositions[index]?.accessibilityLabel(for: row)
                    == "\(row.accessibilityLabel), same text box, \(index + 1) of 2")
        }
        let singleton = state.within(DateInterval(start: start, duration: 1))
        #expect(singleton.orderedIDs == ["1"])
        #expect(singleton.sections[0].fieldGroupPositions == [nil])
    }

    @Test func groupingAcrossMidnightFollowsTheTimeZone() {
        // 23:30 and 00:30 UTC on consecutive days; in UTC+2 both fall on the later day.
        let late = Date(timeIntervalSince1970: 1_796_340_600)  // 3 Dec 23:30 UTC
        let early = late.addingTimeInterval(3_600)  // 4 Dec 00:30 UTC
        let rows = [row("late", late), row("early", early)]
        let now = early.addingTimeInterval(86_400 * 5)
        let utc = DictationsClock(now: now, locale: Self.gb, timeZone: Self.gmt)
        let plusTwo = DictationsClock(now: now, locale: Self.gb, timeZone: TimeZone(secondsFromGMT: 7_200)!)
        let inUTC = DictationsViewState.build(rows: rows, selection: nil, detail: nil, clock: utc)
        #expect(inUTC.sections.map(\.title) == ["Friday 4 December", "Thursday 3 December"])
        let inPlusTwo = DictationsViewState.build(rows: rows, selection: nil, detail: nil, clock: plusTwo)
        #expect(inPlusTwo.sections.map(\.title) == ["Friday 4 December"])
        #expect(inPlusTwo.sections[0].rows.map(\.id) == ["early", "late"])
    }

    @Test func dayHeaderRowTimeAndHallmarkFollowTheLocale() {
        let old = Self.at1402.addingTimeInterval(-86_400 * 4)
        let gbClock = DictationsClock(now: Self.at1402, locale: Self.gb, timeZone: Self.gmt)
        let usClock = DictationsClock(now: Self.at1402, locale: Self.us, timeZone: Self.gmt)
        #expect(DictationsViewState.dayTitle(old, clock: gbClock) == "Sunday 29 November")
        #expect(DictationsViewState.dayTitle(old, clock: usClock) == "Sunday, November 29")
        #expect(DictationsViewState.time(Self.at1402, clock: gbClock) == "14:02")
        let usTime = DictationsViewState.time(Self.at1402, clock: usClock)
        #expect(usTime == "2:02 PM")

        let gb = detailState(detail())
        #expect(gb.hallmark == "on this Mac \u{00B7} Parakeet Ultra \u{00B7} 0.21 s \u{00B7} 14:02")
        #expect(gb.title == "Thursday 3 December")
        #expect(gb.time == "14:02")
        #expect(gb.subtitle == "Notes \u{00B7} 0:12 \u{00B7} English")
        let us = detailState(detail(), clock: Self.clockUS)
        #expect(us.hallmark?.hasSuffix("\u{00B7} 2:02 PM") == true)
        #expect(us.title == "Thursday, December 3")
        #expect(us.time == "2:02 PM")
    }

    @Test func dayHeadersUseTheLibraryLedgerWords() {
        let sections = DictationsViewState.group(
            [row("a", Self.at1402), row("b", Self.at1402.addingTimeInterval(-86_400 * 4))], showFineness: false,
            clock: Self.clockUS)
        #expect(sections.map(\.header) == ["Today", "Sunday"])
        #expect(sections.last?.date == "Sun, Nov 29")
    }

    /// The window's Lens range narrows the list: a day with no row left drops out, and a selection outside the
    /// range clears with its detail.
    @Test func lensRangeNarrowsTheRows() {
        let older = Self.at1402.addingTimeInterval(-86_400 * 4)
        let state = DictationsViewState.build(
            rows: [row("a", Self.at1402), row("b", older)], selection: "b", detail: nil, clock: Self.clockUS)
        #expect(state.rowCount == 2)
        #expect(state.within(nil) == state)
        let today = DateInterval(start: Self.at1402.addingTimeInterval(-60), duration: 3_600)
        let narrowed = state.within(today)
        #expect(narrowed.orderedIDs == ["a"])
        #expect(narrowed.sections.map(\.header) == ["Today"])
        #expect(narrowed.selection == nil)
        #expect(narrowed.rowCount == 1)
    }

    // MARK: AI edit, audio, recovery

    @Test func undoAIEditOnlyWhenCleanedDiffers() {
        #expect(detailState(detail()).undoAIEdit == nil)
        let differs = detailState(detail(raw: "um, ship it", cleaned: "Ship it."))
        #expect(differs.undoAIEdit == "Undo AI Edit")
        #expect(differs.shownText == "Ship it.")
        let undone = detailState(detail(raw: "um, ship it", cleaned: "Ship it.", undone: true, last: true))
        #expect(undone.undoAIEdit == "Redo AI Edit")
        #expect(undone.shownText == "um, ship it")
        #expect(undone.notices.contains(DictationsCopy.pasteLastFollows))
    }

    @Test func expiredAudioHasNoPlayOrRetryAndSaysWhy() {
        let state = detailState(detail(audio: .deleted, retry: [Self.v2]))
        #expect(state.play == nil)
        #expect(state.retry == nil)
        #expect(state.copy && state.actionsEnabled)
        // No window is named: the audio window is not kept with the recording, and the setting may have changed
        // since (QA F8).
        #expect(state.notices == ["Audio deleted. The text stays."])
        let menu = rowState(row("a", Self.at1402, canPlay: false, retry: [Self.v2])).menu
        #expect(menu == [.copy, .correct, .delete, .deleteImmediately])
    }

    @Test func unreadableAudioSaysExactlyThatWithNoAudioControls() {
        let state = detailState(detail(raw: "", status: .untranscribed, audio: .unreadable, retry: [Self.v2]))
        #expect(state.notices == ["Audio can't be read."])
        #expect(state.play == nil)
        #expect(state.retry == nil)
        #expect(state.transcribe == nil)
    }

    @Test func untranscribedOffersTranscribeAndPlayWithoutProvenance() {
        let state = detailState(detail(raw: "", status: .untranscribed, outcome: .failed))
        #expect(state.transcribe == "Transcribe")
        #expect(state.play != nil)
        #expect(state.hallmark == nil)
        #expect(state.finenessLine == nil)
        #expect(state.finenessPopover == nil)
        #expect(state.notices == ["Not transcribed yet. The audio is safe."])
        #expect(!state.copy)
        let marker = rowState(row("a", Self.at1402, preview: "", outcome: .failed, status: .untranscribed))
        #expect(marker.marker == .notTranscribed)
        #expect(marker.menu == [.play, .transcribe, .delete, .deleteImmediately])
    }

    @Test func recoveredRowAndDetailSaySo() {
        let input = row("a", Self.at1402, outcome: .recovered, recovered: true)
        #expect(rowState(input).marker?.title == "Recovered")
        let state = detailState(detail(outcome: .recovered, recovered: true))
        #expect(state.outcomeLine == "Recovered after Halo quit unexpectedly")
    }

    @Test func outcomeMarkersAndLines() {
        #expect(rowState(row("a", Self.at1402, outcome: .copied)).marker?.title == "Copied")
        #expect(rowState(row("a", Self.at1402, outcome: .held)).marker?.title == "Not inserted")
        #expect(rowState(row("a", Self.at1402, outcome: .cancelled)).marker?.title == "Cancelled")
        #expect(rowState(row("a", Self.at1402, outcome: .inserted)).marker == nil)
        for marker in [DictationMarker.recovered, .notTranscribed, .copied, .notInserted, .cancelled] {
            #expect([.info, .attention].contains(marker.status))
        }
        #expect(detailState(detail(outcome: .copied)).outcomeLine == "Copied to the clipboard")
        #expect(detailState(detail(outcome: .held)).outcomeLine == "Held for Paste Last")
        #expect(detailState(detail(outcome: .cancelled)).outcomeLine == "Cancelled; kept for Paste Last")
        #expect(detailState(detail(outcome: .inserted)).outcomeLine == nil)
    }

    // MARK: Fineness

    @Test func compactFinenessOnlyBelowOneThousand() {
        #expect(rowState(row("a", Self.at1402, fineness: Self.cleaned)).compactFineness == "96% your words")
        #expect(rowState(row("a", Self.at1402, fineness: Self.unchanged)).compactFineness == nil)
        #expect(rowState(row("a", Self.at1402, outcome: .copied, fineness: Self.cleaned)).compactFineness == nil)
    }

    @Test func finenessLinePopoverAndAccessibility() {
        let state = detailState(detail(raw: "a b", cleaned: "A b", fineness: Self.cleaned))
        #expect(state.finenessLine == "96% your words, 4% cleaned up")
        #expect(state.finenessPopover == ["fineness 962", "No cleanup ran"])
        // The label is the line; the value adds only the popover, so VoiceOver reads the line once.
        #expect(state.finenessAccessibilityValue == "fineness 962")
        #expect(detailState(detail()).finenessLine == "100% your words")
    }

    @Test func hidingFinenessRemovesLineCompactFigureAndPopover() {
        let state = detailState(detail(fineness: Self.cleaned), showFineness: false)
        #expect(state.finenessLine == nil)
        #expect(state.finenessPopover == nil)
        #expect(state.finenessAccessibilityValue == nil)
        #expect(rowState(row("a", Self.at1402, fineness: Self.cleaned), showFineness: false).compactFineness == nil)
        let built = DictationsViewState.build(
            rows: [row("a", Self.at1402)], selection: "a", detail: detail(fineness: Self.cleaned), showFineness: false,
            clock: Self.clockGB)
        #expect(!built.showFineness)
        #expect(built.detail?.finenessLine == nil)
    }

    // MARK: Retry

    @Test func retryListsOtherEnginesAndIsAbsentWithNone() {
        let one = detailState(detail(retry: [Self.apple]))
        #expect(one.retry == [Self.apple])
        #expect(one.retryTitle == "Retry with Apple Speech")
        let two = detailState(detail(retry: [Self.v2, Self.apple]))
        #expect(two.retryTitle == "Retry")
        #expect(two.retry?.contains(Self.ultra) == false)
        #expect(detailState(detail(retry: [])).retry == nil)
        #expect(detailState(detail(retry: [])).retryTitle == nil)
    }

    /// The controls stay where they were, dimmed, so the focused Retry does not leave the hierarchy.
    @Test func runningRetryShowsProgressWithItsControlsDimmed() {
        let state = detailState(detail(retry: [Self.v2], previous: "Parakeet Ultra", transcription: .running))
        #expect(state.progress == "Transcribing")
        #expect(state.retry == [Self.v2])
        #expect(!state.actionsEnabled)
        #expect(state.restorePrevious != nil)
        let busyRow = DictationRowInput(
            id: "a", createdAt: Self.at1402, preview: "x", retryEngines: [Self.v2], transcribing: true)
        #expect(!rowState(busyRow).menu.contains(.delete))
        #expect(rowState(busyRow).accessibilityLabel.contains("Transcribing"))
    }

    @Test func failedRetryKeepsTextAndSaysSo() {
        let state = detailState(detail(retry: [Self.apple], transcription: .failed(engine: "Parakeet TDT v2")))
        #expect(state.failureLine == "Couldn't transcribe with Parakeet TDT v2. The text is unchanged.")
        #expect(state.shownText == "send the report today")
        #expect(state.retry == [Self.apple])
    }

    @Test func restorePreviousNamesTheEngine() {
        let state = detailState(detail(previous: "Parakeet Ultra"))
        #expect(state.restorePrevious?.title == "Restore Previous Transcript")
        #expect(state.restorePrevious?.help.contains("Parakeet Ultra") == true)
        #expect(detailState(detail()).restorePrevious == nil)
    }

    // MARK: Empty states

    @Test func emptySentenceNamesTheChordAndWindow() {
        for chord in ["Fn", "Control and Option", "Option Space"] {
            let state = DictationsViewState.build(
                rows: [], selection: nil, detail: nil, chord: chord, keepWindow: "30 days", clock: Self.clockGB)
            #expect(state.emptyKind.title == "No dictations yet")
            #expect(
                state.emptyKind.sentence
                    == "Hold \(chord) in any app and speak. Each dictation is kept here, encrypted, for 30 days.")
            #expect(state.emptyKind.actionTitle == "Open Privacy Settings")
            #expect(state.sections.isEmpty)
        }
    }

    @Test func historyOffAndLockedAndNoMatches() {
        let off = DictationsViewState.build(
            rows: [], selection: nil, detail: nil, availability: .historyOff, clock: Self.clockGB)
        #expect(off.emptyKind == .historyOff)
        #expect(off.emptyKind.title == "History is off")
        #expect(off.emptyKind.actionTitle == "Open Privacy Settings")

        let recovered = DictationsViewState.build(
            rows: [row("a", Self.at1402, recovered: true)], selection: nil, detail: nil, availability: .historyOff,
            clock: Self.clockGB)
        #expect(recovered.emptyKind == .historyOffWithRecovered)
        #expect(recovered.emptyKind.sentence == "History is off. These dictations are kept for 24 hours.")
        #expect(recovered.sections.count == 1)

        let locked = DictationsViewState.build(
            rows: [row("a", Self.at1402)], selection: nil, detail: nil, availability: .libraryLocked,
            clock: Self.clockGB)
        #expect(locked.emptyKind == .libraryLocked)
        // QA RES-1: the same words and the same Try Again as Home's unavailable state, never a dead end.
        #expect(locked.emptyKind.title == "Couldn't open your library")
        #expect(
            locked.emptyKind.sentence
                == "Your dictations are still on this Mac. New dictations aren't kept until it opens.")
        #expect(locked.emptyKind.action == .tryAgain)
        #expect(locked.emptyKind.actionTitle == "Try Again")

        // QA RES-3: a full disk is named, with what to do.
        let full = DictationsViewState.build(
            rows: [], selection: nil, detail: nil, availability: .libraryOutOfSpace, clock: Self.clockGB)
        #expect(full.emptyKind == .libraryOutOfSpace)
        #expect(full.emptyKind.title == "Your Mac is out of space")
        #expect(
            full.emptyKind.sentence
                == "Your dictations are still on this Mac. Free up some space, then try again.")
        #expect(full.emptyKind.action == .tryAgain)
        #expect(full.sections.isEmpty)

        let loading = DictationsViewState.build(
            rows: [], selection: nil, detail: nil, availability: .loading, clock: Self.clockGB)
        #expect(loading.emptyKind == .loading)

        // A list that could not be read says so, with Try Again (QA F12).
        let unavailable = DictationsViewState.build(
            rows: [], selection: nil, detail: nil, availability: .unavailable, clock: Self.clockGB)
        #expect(unavailable.emptyKind == .unavailable)
        #expect(unavailable.emptyKind.title == "Couldn't open your library")
        #expect(unavailable.emptyKind.sentence == "Your dictations are still on this Mac.")
        #expect(unavailable.emptyKind.action == .tryAgain)
        #expect(unavailable.emptyKind.actionTitle == "Try Again")
        #expect(unavailable.sections.isEmpty)
    }

    /// The states with no list take the whole section.
    @Test func statesWithNoListFillTheSection() {
        for kind in [
            DictationsEmptyKind.empty(chord: "Fn", windowWords: nil), .historyOff, .libraryLocked, .libraryOutOfSpace,
            .unavailable,
        ] {
            #expect(kind.fillsSection, "\(kind)")
        }
        for kind in [DictationsEmptyKind.none, .historyOffWithRecovered, .loading] {
            #expect(!kind.fillsSection, "\(kind)")
        }
    }

    @Test func copiedRowsSurviveBuildAndRangeFilteringWithoutChangingSelection() {
        let rows = [row("a", Self.at1402), row("b", Self.at1402.addingTimeInterval(-60))]
        let state = DictationsViewState.build(
            rows: rows, selection: "a", detail: detail(), clock: Self.clockGB, copiedID: "b", copiedIDs: ["a", "b"])
        #expect(state.copiedIDs == ["a", "b"])
        #expect(state.copiedID == "b")
        #expect(state.selection == "a")
        let filtered = state.within(DateInterval(start: Self.at1402.addingTimeInterval(-1), duration: 2))
        #expect(filtered.orderedIDs == ["a"])
        #expect(filtered.copiedIDs == ["a", "b"])
        #expect(filtered.selection == "a")
    }

    @Test func copyReadsCopied() {
        #expect(detailState(detail()).copyTitle == "Copy")
        var copied = detail()
        copied.copied = true
        #expect(detailState(copied).copyTitle == "Copied")
    }

    // MARK: Accessibility, keyboard and menu

    @Test func rowAccessibilityLabel() {
        let state = rowState(row("a", Self.at1402, outcome: .copied))
        #expect(state.accessibilityLabel == "14:02, Notes, 12 seconds, Copied, send the report today")
    }

    @Test func playLabelsAreVerbs() {
        #expect(detailState(detail()).play?.label == "Play dictation")
        let playing = detailState(detail(isPlaying: true))
        #expect(playing.play?.label == "Pause dictation")
        #expect(playing.play?.position == "0:04 / 0:12")
        #expect(playing.play?.accessibilityValue == "4 seconds of 12")
    }

    @Test func keyboardMap() {
        typealias K = DictationsKeyCommand
        #expect(K.action(for: .down, focus: .list) == .selectNext)
        #expect(K.action(for: .up, focus: .list) == .selectPrevious)
        #expect(K.action(for: .returnKey, focus: .list) == .open)
        #expect(K.action(for: .commandC, focus: .list) == .copy)
        // Delete moves to Trash with no question (add-trash-everywhere D9).
        #expect(K.action(for: .delete, focus: .list) == .moveToTrash)
        #expect(K.action(for: .space, focus: .list) == .playPause)
        #expect(K.action(for: .commandF, focus: .list) == .search)
        #expect(K.action(for: .commandF, focus: .readingText) == .search)
        #expect(K.action(for: .space, focus: .readingText) == nil)
        #expect(K.action(for: .returnKey, focus: .readingText) == nil)
    }

    @Test func neighborMovesThroughDisplayOrder() {
        let rows = [row("a", Self.at1402), row("b", Self.at1402.addingTimeInterval(-10))]
        let state = DictationsViewState.build(rows: rows, selection: "a", detail: nil, clock: Self.clockGB)
        #expect(state.neighbor(of: "a", offset: 1) == "b")
        #expect(state.neighbor(of: "b", offset: 1) == "b")
        #expect(state.neighbor(of: "b", offset: -1) == "a")
        #expect(state.neighbor(of: nil, offset: 1) == "a")
    }

    @Test func rowMenuListsWhatApplies() {
        let full = rowState(row("a", Self.at1402, retry: [Self.v2, Self.apple], aiEditUndone: false)).menu
        #expect(
            full == [
                .copy, .play, .retry([Self.v2, Self.apple]), .toggleAIEdit(undone: false), .correct, .delete,
                .deleteImmediately,
            ])
        #expect(
            full.map(\.title) == [
                "Copy", "Play", "Retry", "Undo AI Edit", "Correct\u{2026}", "Move to Trash",
                "Delete Immediately\u{2026}",
            ])
        let plain = rowState(row("a", Self.at1402)).menu
        #expect(
            plain.map(\.title) == ["Copy", "Play", "Correct\u{2026}", "Move to Trash", "Delete Immediately\u{2026}"])
        // An untranscribed row has nothing to correct.
        #expect(!rowState(row("a", Self.at1402, status: .untranscribed)).menu.contains(.correct))
    }

    /// Correct… from a menu opens the sheet only for a transcribed dictation with text (D11).
    @Test func aMenuCorrectOpensOnlyWithText() {
        var input = detail()
        input.opensCorrect = true
        #expect(detailState(input).opensCorrect)
        #expect(!detailState(detail()).opensCorrect)
        var untranscribed = detail(raw: "", status: .untranscribed)
        untranscribed.opensCorrect = true
        #expect(!detailState(untranscribed).opensCorrect)
        #expect(DictationsCopy.correctHelp == "Correct Dictation (\u{2318}E)")
    }

    // MARK: Copy sweep

    @Test func noShippedStringIsAPlaceholderOrUsesAnEmDash() {
        var strings: [String] = []
        let inputs: [DictationDetailInput] = [
            detail(), detail(raw: "a", cleaned: "A", undone: true, last: true), detail(outcome: .copied),
            detail(outcome: .held), detail(outcome: .cancelled), detail(recovered: true),
            detail(audio: .deleted),
            detail(raw: "", status: .untranscribed), detail(raw: "", status: .untranscribed, audio: .unreadable),
            detail(retry: [Self.v2], previous: "Parakeet Ultra", transcription: .running),
            detail(transcription: .failed(engine: "Apple Speech")), detail(fineness: Self.cleaned),
        ]
        for input in inputs {
            let s = detailState(input)
            strings += [s.title, s.time, s.subtitle, s.shownText, s.copyTitle] + s.notices
            strings += [
                s.outcomeLine, s.hallmark, s.finenessLine, s.transcribe, s.undoAIEdit, s.progress, s.failureLine,
            ]
            .compactMap { $0 }
            strings +=
                (s.finenessPopover ?? [])
                + [s.play?.label, s.play?.position, s.restorePrevious?.help].compactMap { $0 }
        }
        let kinds: [DictationsEmptyKind] = [
            .empty(chord: "Fn", windowWords: "30 days"), .empty(chord: "Fn", windowWords: nil), .historyOff,
            .historyOffWithRecovered, .libraryLocked, .libraryOutOfSpace, .unavailable,
        ]
        for kind in kinds { strings += [kind.title, kind.sentence, kind.actionTitle].compactMap { $0 } }
        strings += [
            DictationsCopy.moveToTrash, DictationsCopy.deleteImmediately,
            DictationsCopy.audioOnly, DictationsCopy.copied,
            DictationsCopy.transcribed,
        ]
        for text in strings {
            #expect(!text.contains("TODO"), "\(text)")
            #expect(!text.contains("\u{2014}"), "\(text)")
            #expect(!text.lowercased().contains("coming soon"), "\(text)")
        }
    }

    // MARK: Replacements, corrections and learning (add-personalization 9.1 to 9.3)

    private static let threeKinds = [
        DictationReplacementInput(
            ordinal: 0, original: "Safeer", replacement: "Szaphir", kind: .alias, source: .dictionary),
        DictationReplacementInput(
            ordinal: 1, original: "Oluwasean", replacement: "Oluwaseun", kind: .fuzzy, source: .screen,
            canAddToDictionary: true),
        DictationReplacementInput(
            ordinal: 2, original: "my link", replacement: "calendly.com/jon/30", kind: .snippet, source: .snippet),
    ]
    private static let threeText = "Szaphir and Oluwaseun, here is calendly.com/jon/30 for the call"

    @Test func liveReplacementsAreMarkedAndListed() {
        let state = detailState(
            DictationDetailInput(
                id: "a", createdAt: Self.at1402, rawText: Self.threeText, replacements: Self.threeKinds))
        #expect(state.markers.map(\.ordinal) == [0, 1, 2])
        #expect(
            state.markers.map(\.row) == [
                "Safeer \u{2192} Szaphir, from your dictionary",
                "Oluwasean \u{2192} Oluwaseun, a name on screen",
                "my link \u{2192} calendly.com/jon/30, the snippet \u{201C}my link\u{201D}",
            ])
        #expect(state.changesTitle == "3 changes")
        #expect(state.undoAll)
        let text = Self.threeText as NSString
        #expect(
            state.markers.map { text.substring(with: $0.range) } == ["Szaphir", "Oluwaseun", "calendly.com/jon/30"])
        #expect(state.markers[0].accessibilityLabel == "Szaphir, replaced, Safeer")
        #expect(state.markers.map(\.addToDictionary) == [false, true, false])
        // Neutral, never gold (D10).
        for marker in state.markers {
            #expect(marker.color == HaloTokens.Color.ink3)
            #expect(marker.color != HaloTokens.Color.goldInk)
            #expect(marker.color != HaloTokens.Color.goldWash)
            #expect(marker.sentence.hasSuffix("."))
            #expect(!marker.sentence.contains("\u{2014}"))
        }
    }

    @Test func undoneReplacementsAreNotMarked() {
        var items = Self.threeKinds
        items[1].undone = true
        let state = detailState(
            DictationDetailInput(id: "a", createdAt: Self.at1402, rawText: Self.threeText, replacements: items))
        #expect(state.markers.map(\.ordinal) == [0, 2])
        #expect(state.changesTitle == "2 changes")
        let none = detailState(
            DictationDetailInput(
                id: "a", createdAt: Self.at1402, rawText: "Safeer",
                replacements: [
                    DictationReplacementInput(
                        ordinal: 0, original: "Safeer", replacement: "Szaphir", kind: .alias, source: .dictionary,
                        undone: true)
                ]))
        #expect(none.markers.isEmpty)
        #expect(none.changesTitle == nil)
        #expect(!none.undoAll)
    }

    @Test func undoAIEditViewHasNoMarkers() {
        let item = DictationReplacementInput(
            ordinal: 0, original: "joaquin", replacement: "Joaqu\u{ED}n", kind: .exact, source: .dictionary)
        let input = DictationDetailInput(
            id: "a", createdAt: Self.at1402, rawText: "ask Joaqu\u{ED}n about it",
            cleanedText: "Ask Joaqu\u{ED}n about it.",
            aiEditUndone: true, replacements: [item])
        #expect(detailState(input).markers.isEmpty)
        var cleaned = input
        cleaned.aiEditUndone = false
        #expect(detailState(cleaned).markers.count == 1)
        // A correction wins over the AI edit view, and its markers are found again in the corrected text.
        var corrected = input
        corrected.correctedText = "Ask Joaqu\u{ED}n about it today."
        #expect(detailState(corrected).markers.count == 1)
        // A correction that removed the words draws no marker.
        corrected.correctedText = "Ask him about it."
        #expect(detailState(corrected).markers.isEmpty)
    }

    @Test func sourceSentenceForEachKind() {
        func sentence(_ kind: DictationReplacementKind, _ source: DictationReplacementSource) -> String? {
            detailState(
                DictationDetailInput(
                    id: "a", createdAt: Self.at1402, rawText: "for Szaphir",
                    replacements: [
                        DictationReplacementInput(
                            ordinal: 0, original: "Safeer", replacement: "Szaphir", kind: kind, source: source)
                    ])
            ).markers.first?.sentence
        }
        let wrote = "Halo wrote \u{201C}Szaphir\u{201D} for \u{201C}Safeer\u{201D}, "
        #expect(sentence(.alias, .dictionary) == wrote + "from your dictionary.")
        #expect(sentence(.exact, .dictionary) == wrote + "from your dictionary.")
        #expect(sentence(.fuzzy, .screen) == wrote + "a name on screen.")
        #expect(sentence(.alias, .learned) == wrote + "a word Halo learned.")
        #expect(sentence(.ctc, .dictionary) == wrote + "recognized from your dictionary.")
        #expect(sentence(.snippet, .snippet) == wrote + "the snippet \u{201C}Safeer\u{201D}.")
    }

    /// The popover says what Undo does for the kind: a snippet still expands, other kinds stop until the pair is
    /// saved in the dictionary; only the last dictation's Undo changes Paste Last Transcript (D10).
    @Test func undoLineForEachKindAndRecency() {
        func line(_ kind: DictationReplacementKind, last: Bool) -> String? {
            detailState(
                DictationDetailInput(
                    id: "a", createdAt: Self.at1402, rawText: "for Szaphir", isLastTranscript: last,
                    replacements: [
                        DictationReplacementInput(
                            ordinal: 0, original: "Safeer", replacement: "Szaphir", kind: kind,
                            source: kind == .snippet ? .snippet : .dictionary)
                    ])
            ).markers.first?.undoLine
        }
        let stop = "Undo here and stop this replacement. To turn it back on, "
        let paste = " The text you inserted stays as it is; Paste Last Transcript gets your words."
        let stays = " The text you inserted stays as it is."
        #expect(
            line(.alias, last: true)
                == stop + "add \u{201C}Safeer\u{201D} under Sounds like for \u{201C}Szaphir\u{201D} in Settings "
                + "\u{203A} Dictionary." + paste)
        #expect(
            line(.exact, last: false) == stop + "save \u{201C}Szaphir\u{201D} in Settings \u{203A} Dictionary." + stays)
        #expect(line(.snippet, last: false) == "Undo here. The snippet still expands next time." + stays)
        #expect(line(.snippet, last: true) == "Undo here. The snippet still expands next time." + paste)
    }

    @Test func clipboardLineOnlyWithTheNote() {
        func marker(missing: Bool) -> DictationReplacementMarker? {
            detailState(
                DictationDetailInput(
                    id: "a", createdAt: Self.at1402, rawText: "pasted: ",
                    replacements: [
                        DictationReplacementInput(
                            ordinal: 0, original: "paste it", replacement: "pasted: ", kind: .snippet,
                            source: .snippet, clipboardMissing: missing)
                    ])
            ).markers.first
        }
        #expect(
            marker(missing: true)?.clipboardLine
                == "The clipboard was not available, so \u{201C}{clipboard}\u{201D} was left empty.")
        #expect(marker(missing: false)?.clipboardLine == nil)
        #expect(marker(missing: false) != nil)
    }

    @Test func undoAllOnlyWithTwoOrMore() {
        let one = detailState(
            DictationDetailInput(
                id: "a", createdAt: Self.at1402, rawText: Self.threeText, replacements: [Self.threeKinds[0]]))
        #expect(one.changesTitle == "1 change")
        #expect(!one.undoAll)
        let two = detailState(
            DictationDetailInput(
                id: "a", createdAt: Self.at1402, rawText: Self.threeText,
                replacements: Array(Self.threeKinds.prefix(2))))
        #expect(two.undoAll)
    }

    @Test func secondOccurrenceIsMarkedAtItsOwnPlace() {
        let state = detailState(
            DictationDetailInput(
                id: "a", createdAt: Self.at1402, rawText: "Szaphir said Szaphir",
                replacements: [
                    DictationReplacementInput(
                        ordinal: 0, original: "Safeer", replacement: "Szaphir", occurrence: 1, kind: .alias,
                        source: .dictionary)
                ]))
        #expect(state.markers.first?.range == NSRange(location: 13, length: 7))
    }

    @Test func correctedTextReplacesUndoAIEditAndAsksBeforeRetry() {
        var input = DictationDetailInput(
            id: "a", createdAt: Self.at1402, rawText: "send it to safeer", cleanedText: "Send it to Safeer.")
        var state = detailState(input)
        #expect(state.undoAIEdit == "Undo AI Edit")
        #expect(!state.notices.contains(DictationsCopy.correctedByYou))
        #expect(state.correct)
        input.correctedText = "Send it to Szaphir."
        input.confirmingRetry = true
        state = detailState(input)
        #expect(state.shownText == "Send it to Szaphir.")
        #expect(state.undoAIEdit == nil)
        #expect(state.notices.contains("Corrected by you. Use Correct\u{2026} to change it again."))
        #expect(state.retryConfirmation == "Retry replaces your corrected text.")
        input.confirmingRetry = false
        #expect(detailState(input).retryConfirmation == nil)
    }

    @Test func learnedLineNamesOneSpellingOrCountsSeveral() {
        var input = DictationDetailInput(
            id: "a", createdAt: Self.at1402, rawText: "send it to Szaphir",
            learned: [DictationLearnedPair(wrong: "Safeer", right: "Szaphir")])
        #expect(detailState(input).learnedLine == "Halo will write \u{201C}Szaphir\u{201D} for \u{201C}Safeer\u{201D}.")
        #expect(detailState(input).learnedPairs.isEmpty)
        input.learned.append(DictationLearnedPair(wrong: "Marid", right: "Mair\u{E9}ad"))
        #expect(detailState(input).learnedLine == "Halo learned 2 spellings.")
        #expect(detailState(input).learnedPairs.count == 2)
        input.learned = []
        #expect(detailState(input).learnedLine == nil)
    }
}
