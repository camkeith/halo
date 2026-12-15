import AppKit
import HaloUI
import Testing

/// The dial's slot table, labels, menu titles, meta rows, status figure and pinned focus (improve-notch-island
/// D12, D13, D14, D21, task 6.2).
@Suite struct DialCatalogTests {
    private static let chords = DialInputs.Chords(
        dictationKey: "Fn", pauseDictation: "\u{2303}\u{21E7}Space", pasteLast: "\u{2303}\u{2318}V",
        copyLast: "\u{2303}\u{2318}C")

    private static func last(
        _ status: LastDictationInput.Status = .pasteable(prefix: nil), cleaned: Bool = true, endedAt: TimeInterval = 0
    ) -> LastDictationInput {
        LastDictationInput(
            status: status, cleanedDiffers: cleaned, destination: "Slack", time: "14:02", endedAt: endedAt)
    }

    private static func rest(
        _ last: LastDictationInput? = last(), historyOn: Bool = true, showRecent: Bool = false, rows: Int = 0,
        speech: DialInputs.Speech = .ready, now: TimeInterval = 10
    ) -> DialInputs {
        DialInputs(
            layout: .rest, lastDictation: last, historyOn: historyOn, showRecent: showRecent, shelfRowCount: rows,
            speech: speech, frontmostApp: "Safari", microphone: "MacBook Pro Microphone", chords: chords, now: now)
    }

    /// Every layout the dial can draw.
    private static var everyLayout: [DialInputs] {
        var all: [DialInputs] = []
        for history in [true, false] {
            for cleaned in [true, false] {
                all.append(rest(last(cleaned: cleaned), historyOn: history))
                all.append(rest(last(cleaned: cleaned), historyOn: history, showRecent: true, rows: 3))
            }
        }
        all += [
            rest(nil), rest(last(.passwordField)), rest(last(.deleted)), rest(last(.notTranscribed)),
            rest(speech: .downloading), rest(speech: .notReady),
        ]
        for pushToTalk in [true, false] {
            for paused in [true, false] {
                all.append(DialInputs(layout: .capturing(pushToTalk: pushToTalk, paused: paused), chords: chords))
            }
        }
        all.append(DialInputs(layout: .writing, chords: chords))
        for notice in NoticeFixtures.everyNotice() {
            all.append(DialInputs(layout: .notice(notice), chords: chords))
        }
        return all
    }

    private static func ids(_ slots: [DialSlot?]) -> [DialControlID?] { slots.map { $0?.id } }

    @Test func everyFilledSlotHasASymbolAndALabel() {
        for inputs in Self.everyLayout {
            let slots = DialCatalog.slots(for: inputs)
            #expect(slots.count == 8)
            for slot in slots.compactMap({ $0 }) {
                #expect(NSImage(systemSymbolName: slot.symbol, accessibilityDescription: nil) != nil, "\(slot.symbol)")
                #expect(!slot.label.isEmpty)
                #expect(!slot.label.contains("\u{2014}"))
            }
        }
    }

    @Test func noSlotIsANoOp() {
        for inputs in Self.everyLayout {
            for slot in DialCatalog.slots(for: inputs).compactMap({ $0 }) {
                let expected: [DialAction] =
                    switch slot.id {
                    case .start: [.startDictation]
                    case .insert: [.insertNow]
                    case .pause: [.togglePause]
                    case .cancel: [.cancelDictation, .cancelKeepingWords]
                    case .paste: [.pasteLast]
                    case .copy: [.copyLast]
                    case .pasteSpoken: [.pasteLastAsSpoken]
                    case .dictations: [.openDictations]
                    case .recent: [.toggleRecent]
                    case .microphone: [.chooseMicrophone]
                    case .quickAsk: [.openQuickAsk]
                    case .more: [.showMore]
                    case .close: [.closeNotice(presentationID: nil)]
                    case .noticeAction:
                        if case .notice(let notice) = inputs.layout, notice.action != nil {
                            [.notice(notice)]
                        } else {
                            []
                        }
                    case .undoAIEdit, .statusFigure: []
                    }
                #expect(expected.contains(slot.action), "\(slot.id)")
            }
        }
    }

    @Test func pushToTalkHasNoPauseAndAnEmptyPrimary() {
        let slots = DialCatalog.slots(for: DialInputs(layout: .capturing(pushToTalk: true, paused: false)))
        #expect(Self.ids(slots) == [nil, nil, nil, nil, nil, .microphone, .cancel, .more])
        let microphone = slots[5]
        #expect(microphone?.enabled == false)
        #expect(microphone?.label == "Change the microphone after this dictation")
    }

    @Test func capturingAndWritingLayouts() {
        let toggle = DialCatalog.slots(for: DialInputs(layout: .capturing(pushToTalk: false, paused: true)))
        #expect(Self.ids(toggle) == [.insert, .pause, nil, nil, nil, .microphone, .cancel, .more])
        #expect(toggle[1]?.label == "Resume dictation")
        #expect(toggle[1]?.symbol == "play.fill")
        let writing = DialCatalog.slots(for: DialInputs(layout: .writing))
        #expect(Self.ids(writing) == [nil, nil, nil, nil, nil, .microphone, .cancel, .more])
        #expect(writing[6]?.label == "Don't insert")
        #expect(writing[6]?.action == .cancelKeepingWords)
    }

    @Test func noticeLayoutUsesSlotsSevenAndEight() {
        let withAction = DialCatalog.slots(for: DialInputs(layout: .notice(NoticeCatalog.d1(app: "Figma"))))
        #expect(Self.ids(withAction) == [nil, nil, nil, nil, nil, nil, .noticeAction, .close])
        #expect(withAction[6]?.label == "Paste into Figma")
        let without = DialCatalog.slots(for: DialInputs(layout: .notice(NoticeCatalog.d9())))
        #expect(Self.ids(without) == [nil, nil, nil, nil, nil, nil, nil, .close])
    }

    @Test func everySlotKeepsItsPosition() {
        var positions: [DialControlID: Set<Int>] = [:]
        for inputs in Self.everyLayout {
            for (index, slot) in DialCatalog.slots(for: inputs).enumerated() {
                if let slot { positions[slot.id, default: []].insert(index) }
            }
        }
        let expected: [DialControlID: Set<Int>] = [
            .start: [0], .insert: [0], .paste: [1], .pause: [1], .copy: [2], .pasteSpoken: [3],
            .dictations: [4], .recent: [4], .microphone: [5], .cancel: [6], .noticeAction: [6],
            .more: [7], .close: [7],
        ]
        #expect(positions == expected)
    }

    @Test func theRowFitsTheContentWidth() {
        var end: CGFloat = 0
        for index in 0..<DialCatalog.slotCount {
            let frame = DialCatalog.slotFrame(index)
            #expect(frame.x >= end)
            end = frame.x + frame.width
        }
        #expect(end <= NotchLayout.contentWidth)
        #expect(NotchLayout.contentWidth == 296)
    }

    @Test func slotFourIsPasteAsSpokenInBothHistoryModes() {
        for history in [true, false] {
            let changed = DialCatalog.slots(for: Self.rest(Self.last(cleaned: true), historyOn: history))
            #expect(changed[3]?.id == .pasteSpoken)
            #expect(changed[3]?.label == "Paste as spoken into Safari")
            #expect(changed[3]?.alternate == .copyLastAsSpoken)
            let unchanged = DialCatalog.slots(for: Self.rest(Self.last(cleaned: false), historyOn: history))
            #expect(unchanged[3] == nil)
            #expect(unchanged[1]?.id == .paste)
        }
    }

    @Test func undoAIEditIsNeverASlot() {
        for inputs in Self.everyLayout {
            #expect(!DialCatalog.slots(for: inputs).contains { $0?.id == .undoAIEdit })
        }
        #expect(DialCatalog.aiEditConfirmation(undone: true) == "Paste and Copy now use your words as spoken")
        #expect(DialCatalog.aiEditConfirmation(undone: false) == "Paste and Copy now use Halo's cleanup")
    }

    @Test func undoRequiresHistoryAndChangedWords() {
        #expect(DialCatalog.aiEditMenuTitle(historyOn: true, cleanedDiffers: true, undone: false) == "Undo AI Edit")
        #expect(DialCatalog.aiEditMenuTitle(historyOn: false, cleanedDiffers: true, undone: false) == nil)
        #expect(DialCatalog.aiEditMenuTitle(historyOn: true, cleanedDiffers: false, undone: false) == nil)
    }

    @Test func redoRemainsAvailableOnceTheRawWordsAreCurrent() {
        #expect(DialCatalog.aiEditMenuTitle(historyOn: true, cleanedDiffers: false, undone: true) == "Redo AI Edit")
        #expect(DialCatalog.aiEditMenuTitle(historyOn: false, cleanedDiffers: false, undone: true) == nil)
    }

    @Test func menuTitlesMatchTheParityTable() {
        let expected: [(DialControlID, String)] = [
            (.start, "Start Dictation"), (.insert, "Insert Now"), (.pause, "Pause Dictation"),
            (.cancel, "Cancel Dictation"), (.paste, "Paste Last Transcript"), (.copy, "Copy Last Transcript"),
            (.pasteSpoken, "Paste Last Transcript as Spoken"), (.undoAIEdit, "Undo AI Edit"),
            (.dictations, "Open Dictations"), (.microphone, "Microphone"), (.quickAsk, "Ask Halo…"),
        ]
        for (id, title) in expected {
            #expect(DialCatalog.menuTitle(id) == title)
        }
        #expect(DialCatalog.menuTitle(.pause, paused: true) == "Resume Dictation")
        #expect(DialCatalog.menuTitle(.undoAIEdit, aiEditUndone: true) == "Redo AI Edit")
        for exempt in [DialControlID.more, .close, .noticeAction, .statusFigure, .recent] {
            #expect(DialCatalog.menuTitle(exempt) == nil)
        }
        #expect(DialControlID.allCases.filter { DialCatalog.menuTitle($0) != nil }.count == 11)
    }

    @Test func unpasteableLastDictationLeavesSlotsTwoToFourEmpty() {
        for status in [LastDictationInput.Status.passwordField, .deleted, .notTranscribed] {
            let slots = DialCatalog.slots(for: Self.rest(Self.last(status)))
            #expect(Self.ids(slots) == [.start, nil, nil, nil, .dictations, .microphone, nil, .more])
        }
        let none = DialCatalog.slots(for: Self.rest(nil))
        #expect(Self.ids(none) == [.start, nil, nil, nil, .dictations, .microphone, nil, .more])
    }

    @Test func startIsDisabledWithItsReason() {
        let downloading = DialCatalog.slots(for: Self.rest(speech: .downloading))[0]
        #expect(downloading?.enabled == false)
        #expect(downloading?.label == "Start dictation: model downloading")
        #expect(downloading?.caption == "Start dictation: model downloading")
        let missing = DialCatalog.slots(for: Self.rest(speech: .notReady))[0]
        #expect(missing?.label == "Start dictation: speech model isn't ready")
        let ready = DialCatalog.slots(for: Self.rest())[0]
        #expect(ready?.enabled == true)
        #expect(ready?.caption == "Start dictation Fn")
    }

    @Test func captionsCarryTheChord() {
        let slots = DialCatalog.slots(for: Self.rest())
        #expect(slots[1]?.caption == "Paste into Safari \u{2303}\u{2318}V")
        #expect(slots[5]?.label == "Microphone: MacBook Pro Microphone")
        var unknown = Self.rest()
        unknown.frontmostApp = nil
        #expect(DialCatalog.slots(for: unknown)[1]?.label == "Paste last dictation")
        var copied = Self.rest()
        copied.copyConfirmed = true
        #expect(DialCatalog.slots(for: copied)[2]?.label == "Copied")
        #expect(DialCatalog.slots(for: copied)[2]?.symbol == "checkmark")
    }

    @Test func slotFiveIsRecentOnlyWithTheShelf() {
        #expect(DialCatalog.slots(for: Self.rest(showRecent: false, rows: 3))[4]?.id == .dictations)
        #expect(DialCatalog.slots(for: Self.rest(showRecent: true, rows: 0))[4]?.id == .dictations)
        #expect(DialCatalog.slots(for: Self.rest(historyOn: false, showRecent: true, rows: 3))[4]?.id == .dictations)
        var open = Self.rest(showRecent: true, rows: 3)
        #expect(DialCatalog.slots(for: open)[4]?.id == .recent)
        open.hubOpen = true
        #expect(DialCatalog.slots(for: open)[4]?.pressed == true)
        #expect(DialCatalog.slots(for: open)[4]?.label == "Hide recent dictations")
    }

    @Test func outcomeMetaRowsLastOneHundredTwentySeconds() {
        typealias P = DialCatalog.Prefix
        let cases: [(LastDictationInput, String, String)] = [
            (
                LastDictationInput(
                    status: .pasteable(prefix: P.copied), destination: "Microsoft Word", time: "14:02", endedAt: 0),
                "Copied, not typed \u{00B7} Microsoft Word \u{00B7} 14:02", "Microsoft Word \u{00B7} 14:02"
            ),
            (
                LastDictationInput(status: .pasteable(prefix: P.saved), time: "14:02", endedAt: 0),
                "Saved to Dictations \u{00B7} 14:02", "14:02"
            ),
            (
                LastDictationInput(status: .pasteable(prefix: P.notInserted), time: "14:02", endedAt: 0),
                "Not inserted \u{00B7} 14:02", "14:02"
            ),
            (
                LastDictationInput(status: .pasteable(prefix: P.cancelled), time: "14:02", endedAt: 0),
                "Cancelled, not typed \u{00B7} 14:02", "14:02"
            ),
            (
                LastDictationInput(status: .notTranscribed, time: "14:02", endedAt: 0),
                "Not transcribed \u{00B7} 14:02", "14:02"
            ),
            (
                LastDictationInput(status: .passwordField, time: "14:02", endedAt: 0),
                "Not typed into a password field, not kept", "14:02"
            ),
        ]
        for (last, fresh, stale) in cases {
            #expect(DialCatalog.metaRow(for: Self.rest(last, now: 119)) == fresh)
            #expect(DialCatalog.metaRow(for: Self.rest(last, now: 120)) == stale)
        }
        let cancelled = Self.rest(cases[3].0, now: 5)
        #expect(DialCatalog.slots(for: cancelled)[1]?.id == .paste)
        #expect(DialCatalog.metaRow(for: Self.rest(Self.last(), now: 5)) == "Slack \u{00B7} 14:02")
        #expect(DialCatalog.metaRow(for: Self.rest(nil)) == "Hold Fn to dictate")
        #expect(DialCatalog.metaRow(for: Self.rest(Self.last(.deleted))) == "Hold Fn to dictate")
    }

    /// VoiceOver reserves Control and Option (add-onboarding-shortcuts): the rest hint says so and Start stays.
    @Test func reservedDictationKeyChangesTheHintAndKeepsStart() {
        var inputs = Self.rest(nil)
        inputs.chords.dictationKey = "Control and Option"
        #expect(DialCatalog.metaRow(for: inputs) == "Hold Control and Option to dictate")
        inputs.chords.dictationKey = nil
        #expect(DialCatalog.metaRow(for: inputs) == "VoiceOver uses Control and Option.")
        let start = DialCatalog.slots(for: inputs)[0]
        #expect(start?.id == .start)
        #expect(start?.caption == "Start dictation")
    }

    @Test func pinnedFocusSkipsEmptySlotsAndEntersTheShelf() {
        let slots = DialCatalog.slots(for: Self.rest(Self.last(cleaned: false), showRecent: true, rows: 3))
        #expect(Self.ids(slots) == [.start, .paste, .copy, nil, .recent, .microphone, nil, .more])
        var focus = PinnedFocus(slots: slots)
        #expect(focus.position == .slot(0))
        focus.move(.right, slots: slots, shelfRows: 0)
        focus.move(.right, slots: slots, shelfRows: 0)
        #expect(focus.position == .slot(2))
        focus.move(.right, slots: slots, shelfRows: 0)
        #expect(focus.position == .slot(4))
        focus.move(.right, slots: slots, shelfRows: 0)
        focus.move(.right, slots: slots, shelfRows: 0)
        #expect(focus.position == .slot(7))
        focus.move(.right, slots: slots, shelfRows: 0)
        #expect(focus.position == .slot(7))
        focus.move(.down, slots: slots, shelfRows: 0)
        #expect(focus.position == .slot(7))
        focus.move(.down, slots: slots, shelfRows: 2)
        #expect(focus.position == .shelfRow(0))
        focus.move(.down, slots: slots, shelfRows: 2)
        focus.move(.down, slots: slots, shelfRows: 2)
        #expect(focus.position == .shelfRow(1))
        focus.move(.up, slots: slots, shelfRows: 2)
        focus.move(.up, slots: slots, shelfRows: 2)
        #expect(focus.position == .slot(7))
    }

    @Test func pinnedFocusSkipsDisabledSlots() {
        let slots = DialCatalog.slots(for: DialInputs(layout: .capturing(pushToTalk: true, paused: false)))
        var focus = PinnedFocus(slots: slots)
        #expect(focus.position == .slot(6))
        focus.move(.left, slots: slots, shelfRows: 0)
        #expect(focus.position == .slot(6))
    }

    @Test func statusFiguresSupplyTheirLabelsAndSymbols() {
        let p2 = NoticeCatalog.h2()
        let p1 = NoticeCatalog.d1(app: "Figma")
        let figure = StatusFigure.download(modelName: "Parakeet Ultra", percent: 62)
        #expect(figure.figure == "62%")
        #expect(figure.label == "Parakeet Ultra 62% downloaded")
        #expect(StatusFigure.notice(p2).symbol == "exclamationmark.triangle.fill")
        for figure in [StatusFigure.notice(p2), .notice(p1), figure] {
            #expect(NSImage(systemSymbolName: figure.symbol, accessibilityDescription: nil) != nil)
        }
    }
}
