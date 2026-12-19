import Testing

@testable import HaloUI

/// The Shortcuts step's state and Complete's "Your shortcuts" block (add-onboarding-shortcuts D1, D5 to D9).
@Suite struct OnboardingShortcutsStateTests {
    private typealias Key = DictationSettingsViewState.Key

    private func sheet(
        key: Key = .fn, behavior: DictationSettingsViewState.KeyBehavior = .hold, copy: KeyChord? = nil
    ) -> ShortcutSheet {
        ShortcutSheet.make(
            key: key, behavior: behavior, keySpace: true, toggle: nil,
            pause: KeyChord(KeyChord.space, [.control, .shift]), paste: KeyChord("v", [.control, .command]),
            copy: copy ?? KeyChord("c", [.control, .command]), windowRows: [])
    }

    private func step(
        key: Key = .fn, behavior: DictationSettingsViewState.KeyBehavior = .hold,
        _ build: (inout ShortcutsStepState) -> Void = { _ in }
    ) -> ShortcutsStepState {
        var state = ShortcutsStepState(selectedKey: key, sheet: sheet(key: key, behavior: behavior))
        build(&state)
        return state
    }

    private func labels(_ caps: [KeyCap]) -> [String] { caps.map(\.label) }

    // MARK: Step (5.1)

    @Test func stepOrderAndPlateName() {
        let cases = OnboardingStep.allCases
        let tryIt = cases.firstIndex(of: .tryIt)!
        #expect(cases[tryIt + 1] == .shortcuts)
        #expect(cases[tryIt + 2] == .anywhere)
        let state = OnboardingViewState(
            currentStep: .shortcuts, numberedSteps: [.microphone, .typing, .tryIt, .shortcuts, .anywhere],
            typingListName: "Accessibility", appName: "Halo")
        #expect(state.name(of: .shortcuts) == "Shortcuts")
        #expect(state.number(of: .shortcuts) == 4)
        #expect(state.stepIndexLabel == "Step 4 of 5, Shortcuts")
        #expect(state.headline == "Your shortcuts.")
        #expect(state.paragraph == nil)
        #expect(state.doesLine == nil)
        #expect(state.primaryButton == .continue)
        #expect(state.primaryEnabled)
        #expect(state.secondaryButtons.isEmpty)
        #expect(state.permissionName == nil)
    }

    @Test func cardsShowEveryKeyWithTheStoredOneSelected() {
        let state = step(key: .rightOption) { $0.keysDown = [.rightCommand] }
        #expect(state.cards.map(\.key) == [.fn, .rightOption, .rightCommand, .controlOption])
        #expect(state.cards.filter(\.selected).map(\.key) == [.rightOption])
        #expect(state.cards.filter(\.down).map(\.key) == [.rightCommand])
        #expect(
            state.cards.map { labels($0.caps) } == [
                ["fn"], ["right option"], ["right command"], ["control", "option"],
            ])
    }

    @Test func practiceRowsWithTheDefaults() {
        let rows = step().rows
        #expect(
            rows.map(\.id) == [
                "hold", "lock", "pauseDictation", "cancel", "pasteLastTranscript", "copyLastTranscript",
            ])
        #expect(
            rows.map { labels($0.caps) } == [
                ["fn"], ["fn", "×2"], ["control", "shift", "space"], ["esc"], ["control", "command", "V"],
                ["control", "command", "C"],
            ])
        #expect(rows.filter(\.changeable).map(\.id) == ["pauseDictation", "pasteLastTranscript", "copyLastTranscript"])
        #expect(!rows.contains { $0.practiced || $0.emphasized || $0.down || $0.recording || $0.conflict != nil })
    }

    @Test func practicedEmphasizedDownAndRecordingRows() {
        let rows = step {
            $0.practiced = ["hold", "cancel"]
            $0.emphasized = ["pauseDictation"]
            $0.chordsDown = ["pauseDictation"]
            $0.recording = "copyLastTranscript"
        }.rows
        #expect(rows.filter(\.practiced).map(\.id) == ["hold", "cancel"])
        #expect(rows.filter(\.emphasized).map(\.id) == ["pauseDictation"])
        #expect(rows.filter(\.down).map(\.id) == ["pauseDictation"])
        #expect(rows.filter(\.recording).map(\.id) == ["copyLastTranscript"])
        #expect(rows.first { $0.id == "pauseDictation" }?.practicedAnnouncement == "Pause or resume works.")
    }

    @Test func tapBehaviorHidesTheLockRow() {
        let state = step(behavior: .tap)
        #expect(
            state.rows.map(\.id) == ["hold", "pauseDictation", "cancel", "pasteLastTranscript", "copyLastTranscript"])
        #expect(state.rows.first?.label == "Tap to start and stop")
        #expect(state.stageLabels.map(\.text) == ["Tap to start and stop"])
    }

    @Test func clearedChordReadsNotSet() {
        var state = step()
        state.sheet = ShortcutSheet.make(
            key: .fn, behavior: .hold, keySpace: true, toggle: nil,
            pause: KeyChord(KeyChord.space, [.control, .shift]), paste: KeyChord("v", [.control, .command]),
            copy: nil, windowRows: [])
        #expect(state.rows.first { $0.id == "copyLastTranscript" }?.notSet == true)
    }

    // MARK: Conflicts (D7)

    @Test func globeConflictLinesForEveryGlobeAction() {
        for globe in GlobeKey.allCases {
            let state = step {
                $0.globe = globe
                $0.globeGuideLines = ["Keyboard › Press 🌐 key to › Do Nothing"]
            }
            if globe == .doNothing || globe == .notRead {
                #expect(state.keyConflict == nil)
                #expect(state.keyConflictLine == nil)
                #expect(state.keyConflictGuideLines.isEmpty)
                #expect(!state.offersGlobeFix)
            } else {
                #expect(state.keyConflict == .globe(globe))
                #expect(state.keyConflictLine == globe.advice)
                #expect(state.keyConflictGuideLines == ["Keyboard › Press 🌐 key to › Do Nothing"])
                #expect(state.offersGlobeFix)
            }
        }
        #expect(
            step { $0.globe = .emojiAndSymbols }.keyConflictLine?.hasPrefix("Your Globe key opens Emoji & Symbols.")
                == true)
    }

    @Test func controlAndOptionHidesTheGlobeConflict() {
        for key in [Key.controlOption, .rightOption, .rightCommand] {
            let state = step(key: key) { $0.globe = .emojiAndSymbols }
            #expect(state.keyConflict == nil)
            #expect(!state.offersGlobeFix)
        }
    }

    @Test func voiceOverConflictOnlyForControlAndOption() {
        let state = step(key: .controlOption) { $0.voiceOver = true }
        #expect(state.keyConflict == .voiceOver)
        #expect(
            state.keyConflictLine
                == "VoiceOver uses Control and Option, so they won't start dictation while it runs. Choose another "
                + "key to dictate with VoiceOver.")
        #expect(state.keyConflictGuideLines.isEmpty)
        #expect(!state.offersGlobeFix)
        #expect(state.cards.count == 4)
        #expect(step(key: .fn) { $0.voiceOver = true }.keyConflict == nil)
    }

    @Test func chordConflictLines() {
        #expect(ShortcutsStepState.ChordConflict.system.line == "macOS uses this shortcut.")
        #expect(ShortcutsStepState.ChordConflict.system.guideLine == "System Settings › Keyboard › Keyboard Shortcuts…")
        #expect(ShortcutsStepState.ChordConflict.otherApp.line == "Another app uses this shortcut.")
        #expect(ShortcutsStepState.ChordConflict.otherApp.guideLine == nil)
        let rows = step {
            $0.chordConflicts = ["pasteLastTranscript": .system, "copyLastTranscript": .otherApp]
        }.rows
        #expect(rows.first { $0.id == "pasteLastTranscript" }?.conflict == .system)
        #expect(rows.first { $0.id == "copyLastTranscript" }?.conflict == .otherApp)
        #expect(rows.filter { $0.conflict != nil }.count == 2)
    }

    // MARK: Stage (D6)

    @Test func stageFollowsTheDemoThenThePractice() {
        let demo = step(key: .rightOption) { $0.demo = .holdDown }
        #expect(labels(demo.stageCaps) == ["right option"])
        #expect(demo.stageKeyDown)
        #expect(demo.stageEmphasis == .hold)
        #expect(demo.stageLabels.map(\.text) == ["Hold to talk", "Double-tap to lock"])
        #expect(step { $0.demo = .locked }.stageEmphasis == .lock)
        #expect(step { $0.demo = .rest }.stageEmphasis == nil)
        let practice = step {
            $0.keysDown = [.fn]
            $0.bar = FloatingBarModel(kind: .listening(labeled: true))
        }
        #expect(practice.stageKeyDown)
        #expect(practice.stageEmphasis == .lock)
        #expect(step { $0.bar = FloatingBarModel(kind: .writing(labeled: false)) }.stageEmphasis == .hold)
        #expect(
            step(behavior: .tap) { $0.bar = FloatingBarModel(kind: .listening(labeled: true)) }.stageEmphasis == .hold)
    }

    @Test func demoScript() {
        let phases = ShortcutsDemoPhase.allCases
        #expect(phases.first == .holdDown)
        #expect(phases.last == .lockReady)
        #expect(phases.filter(\.keyDown) == [.holdDown, .firstTap, .secondTap, .stopTap])
        #expect(ShortcutsDemoPhase.holdDown.barKind == .listening(labeled: false))
        #expect(ShortcutsDemoPhase.locked.barKind == .listening(labeled: true))
        #expect(ShortcutsDemoPhase.lockReady.barKind == .ready(labeled: true))
        let total = phases.map(\.duration).reduce(0, +)
        #expect(total > 5 && total < 8)
    }

    // MARK: Complete block (5.3)

    private func complete(_ key: Key, behavior: DictationSettingsViewState.KeyBehavior = .hold, ready: Bool = true)
        -> OnboardingViewState
    {
        OnboardingViewState(
            currentStep: .complete, numberedSteps: [.microphone, .typing, .tryIt, .shortcuts, .anywhere],
            typingListName: "Accessibility", appName: "Halo",
            completion: [
                CompletionRow(name: "Microphone", value: "Allowed", kind: .status(.ready)),
                CompletionRow(
                    name: ShortcutsSummary.title, value: ready ? "Ready" : "Off",
                    kind: .shortcuts(ready ? .ready : .attention)),
            ],
            completionSheet: sheet(key: key, behavior: behavior))
    }

    @Test func completeBlockForFn() throws {
        let summary = try #require(complete(.fn).shortcutsSummary)
        #expect(summary.cells.map(\.id) == ["hold", "lock"])
        #expect(labels(summary.cells[0].caps) == ["fn"])
        #expect(summary.cells[0].label == "Hold to talk")
        #expect(summary.cells[0].status == .ready)
        #expect(summary.cells[0].statusText == "Ready")
        #expect(labels(summary.cells[1].caps) == ["fn", "×2"])
        #expect(summary.cells[1].status == nil)
        #expect(summary.accessibilityLabel == "Hold to talk, Fn, Ready; Lock hands-free, Fn, twice")
    }

    @Test func completeBlockForRightOption() throws {
        let summary = try #require(complete(.rightOption).shortcutsSummary)
        #expect(labels(summary.cells[0].caps) == ["right option"])
        #expect(labels(summary.cells[1].caps) == ["right option", "×2"])
        #expect(KeyCap.accessibilityLabel(summary.cells[1].caps) == "Right Option, twice")
    }

    @Test func completeBlockForControlAndOptionAndTap() throws {
        let control = try #require(complete(.controlOption).shortcutsSummary)
        #expect(labels(control.cells[0].caps) == ["control", "option"])
        let tap = try #require(complete(.rightCommand, behavior: .tap).shortcutsSummary)
        #expect(tap.cells.map(\.id) == ["hold"])
        #expect(tap.cells[0].label == "Tap to start and stop")
        #expect(labels(tap.cells[0].caps) == ["right command"])
    }

    @Test func completeBlockOffStatus() throws {
        let summary = try #require(complete(.fn, ready: false).shortcutsSummary)
        #expect(summary.cells[0].status == .attention)
        #expect(summary.cells[0].statusText == "Off")
        #expect(!complete(.fn).completion.contains { $0.name == "Fn key" })
    }

    @Test func noBlockWithoutTheSheetOrTheRow() {
        var state = complete(.fn)
        state.completionSheet = nil
        #expect(state.shortcutsSummary == nil)
        var noRow = complete(.fn)
        noRow.completion = [CompletionRow(name: "Microphone", value: "Allowed", kind: .status(.ready))]
        #expect(noRow.shortcutsSummary == nil)
    }
}
