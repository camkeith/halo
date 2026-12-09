import Foundation
import HaloCore
import HaloPlatform
import Testing

/// Learning from the same field at the next dictation (add-personalization D12): one in-memory record of the last
/// verified insertion, read back once in the next session's context read.
@Suite @MainActor struct AutoLearnTests {
    /// A Notes field: "Hello " before the caret, nothing after it. The first dictation inserts "ask Owen Marid about the
    /// plan"; by the next key-down the user has changed it to "ask Eoin Mairéad about the plan".
    private static func rig() -> DictationRig {
        let rig = DictationRig()
        rig.ax.setContext(
            ContextRead(around: "Hello ", aroundCaret: 6, fieldRegion: "Hello ask Eoin Mairéad about the plan"))
        rig.speech.setDefaultText("ask Owen Marid about the plan")
        rig.controller.startListening()
        return rig
    }

    private static func dictate(_ rig: DictationRig) async {
        await DictationControllerTests.dictate(rig)
        #expect(await eventually { rig.controller.lastPersonalization != nil })
    }

    @Test func theSameElementIsReadOnceWithLearnAndGivesThePairs() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 1 })
        #expect(rig.ax.contextReads[0].options.learn == false)
        #expect(await eventually { rig.world.snapshot.value.value.hasSuffix("ask Owen Marid about the plan") })

        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads[1].options.learn)
        #expect(await eventually { rig.learnedPairs.count == 1 })
        #expect(
            rig.learnedPairs.first?.pairs == [
                LearnedPair(wrong: "Owen", right: "Eoin"), LearnedPair(wrong: "Marid", right: "Mairéad"),
            ])
        #expect(await eventually { rig.controller.lastPersonalization?.learnRead == true })
        // Only the record of the second insertion is left; a third dictation into the field learns from it alone.
        #expect(rig.ax.contextReads.count == 2)
    }

    @Test func aDifferentElementIsNotReadForLearning() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.ax.setFocus(focus(.native, token: 2), pid: DictationRig.notes.pid)
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads[1].options.learn == false)
        #expect(rig.learnedPairs.isEmpty)
    }

    @Test func afterTenMinutesNothingIsRead() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.advance(.seconds(11 * 60))
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads[1].options.learn == false)
        #expect(rig.learnedPairs.isEmpty)
    }

    @Test func sleepClearsTheRecord() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.controller.systemWillSleep()
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads[1].options.learn == false)
        #expect(rig.learnedPairs.isEmpty)
    }

    @Test func learningOffKeepsNoRecord() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.personalization.learn = false
        await Self.dictate(rig)
        rig.personalization.learn = true
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 3 })
        #expect(rig.ax.contextReads.map(\.options.learn) == [false, false, false])
        #expect(rig.learnedPairs.isEmpty)
    }

    @Test func anotherAppDropsTheRecord() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.frontmost = DictationRig.mail
        await Self.dictate(rig)
        rig.frontmost = DictationRig.notes
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 3 })
        #expect(rig.ax.contextReads.map(\.options.learn) == [false, false, false])
    }

    /// Another app coming to the front drops the record, even with no dictation there (the app calls
    /// `dropInsertionRecord(unlessIn:)` on every activation); the same app coming back keeps it.
    @Test func anAppChangeWithoutDictatingDropsTheRecord() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.controller.dropInsertionRecord(unlessIn: DictationRig.notes.pid)
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads[1].options.learn)

        rig.controller.dropInsertionRecord(unlessIn: DictationRig.mail.pid)
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 3 })
        #expect(rig.ax.contextReads[2].options.learn == false)
    }

    @Test func aScreenLockDropsTheRecord() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.controller.dropInsertionRecord()
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads[1].options.learn == false)
        #expect(rig.learnedPairs.isEmpty)
    }

    @Test func aSecureFieldIsNeverRead() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.fnDown()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: nil)) })
        rig.fnUp()
        #expect(await eventually { rig.speech.count("cancel") == 1 })
        #expect(rig.ax.contextReads.count == 1)
        #expect(rig.learnedPairs.isEmpty)
    }

    @Test func theLogLinesCarryCountsOnly() async {
        let rig = Self.rig()
        await Self.dictate(rig)
        await Self.dictate(rig)
        #expect(await eventually { rig.learnedPairs.count == 1 })
        #expect(await eventually { rig.controller.lastPersonalization?.learnRead == true })
        let lines = [
            rig.controller.lastPersonalization?.doneFields ?? "",
            PersonalizationLogLine.learned(pairs: rig.learnedPairs.first?.pairs.count ?? 0),
        ]
        for line in lines {
            for word in ["Owen", "Marid", "Eoin", "Mairéad", "Hello"] { #expect(!line.contains(word)) }
        }
        #expect(lines[0].contains("learnRead=1"))
    }
}
