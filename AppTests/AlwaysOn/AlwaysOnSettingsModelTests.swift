import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Settings › Always-on over the controller and the store seam (add-always-on D9, D11, task 5.7).
@MainActor @Suite struct AlwaysOnSettingsModelTests {
    private static let now = Date(timeIntervalSince1970: 1_000_000_000)
    private static let day: TimeInterval = 86_400

    private static func model(_ rig: AlwaysOnRig, open: Bool = true) -> AlwaysOnSettingsModel {
        let model = AlwaysOnSettingsModel(
            settings: rig.settings, controller: { [weak rig] in rig?.controller }, now: { now })
        if open { model.library = rig.library }
        return model
    }

    @Test func thePaneShowsTheControllersState() async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig, open: false)
        #expect(model.state == AlwaysOnSettingsViewState())
        model.library = rig.library
        rig.library.setBytes(1_200_000_000)
        await model.refreshSpaceUsed()
        #expect(model.state.canDeleteAll)
        #expect(model.state.spaceUsed == ByteCountFormatter.string(fromByteCount: 1_200_000_000, countStyle: .file))

        model.actions.setOn(true)
        #expect(model.state.isOn)
        #expect(model.state.stateLine == "Recording")
        #expect(model.state.offer == nil)
        rig.controller.meetingActivityChanged(.recording("m"))
        #expect(model.state.stateLine == "Paused during your meeting")
        #expect(model.state.offer == .waits, "Resume cannot lift a meeting's pause")
        rig.controller.pause(from: .settings)
        #expect(model.state.offer == .resume)
        model.actions.resume()
        #expect(model.state.offer == .waits)
        model.actions.setOn(false)
        #expect(!model.state.isOn)
        #expect(model.state.stateLine == nil)
    }

    @Test func theSwitchAsksForConsentFirst() {
        let rig = AlwaysOnRig(consented: false)
        let model = Self.model(rig)
        model.actions.setOn(true)
        #expect(rig.consents.count == 1)
        #expect(!model.state.isOn)
    }

    // MARK: Windows (D9)

    /// The scenario "Shorter choice": Halo names the number and erases only after they agree.
    @Test func aShorterWindowThatErasesAsksFirst() async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig)
        rig.library.setCount(12)
        model.actions.setTextRetention("thirtyDays")
        #expect(await eventually { model.state.confirmation != nil })
        #expect(
            model.state.confirmation
                == "Delete the words of 12 conversations older than 30 days now? This can't be undone.")
        #expect(model.state.textRetention == "thirtyDays", "The picker shows the choice while it is asked")
        #expect(rig.settings.textRetention == .ninetyDays)
        #expect(rig.library.calls == [.count(textBefore: Self.now - 30 * Self.day, audioBefore: nil)])

        model.actions.cancelShorterWindow()
        #expect(model.state.textRetention == "ninetyDays")
        #expect(rig.library.calls.count == 1, "Cancel erased something")

        model.actions.setTextRetention("thirtyDays")
        #expect(await eventually { model.state.confirmation != nil })
        model.actions.confirmShorterWindow()
        #expect(await eventually { rig.library.calls.count == 3 })
        #expect(rig.settings.textRetention == .thirtyDays)
        #expect(rig.library.calls.last == .retention(textSeconds: 30 * Self.day, audioSeconds: Self.day))
    }

    @Test func aShorterAudioWindowCountsAudioAndSaysTheWordsStay() async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig)
        rig.library.setCount(1)
        model.actions.setAudioRetention("oneHour")
        #expect(await eventually { model.state.confirmation != nil })
        #expect(
            model.state.confirmation == "Delete the audio of 1 conversation older than 1 hour now? The words stay.")
        #expect(rig.library.calls == [.count(textBefore: nil, audioBefore: Self.now - 3_600)])
    }

    @Test(arguments: ["oneYear", "forever"])
    func aLongerWindowIsWrittenAtOnce(choice: String) async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig)
        rig.library.setCount(5)
        model.actions.setTextRetention(choice)
        #expect(await eventually { rig.library.calls.count == 1 })
        #expect(rig.settings.textRetention.rawValue == choice)
        #expect(model.state.confirmation == nil)
        #expect(
            rig.library.calls
                == [.retention(textSeconds: choice == "forever" ? nil : 365 * Self.day, audioSeconds: Self.day)])
    }

    @Test func aShorterWindowThatErasesNothingIsWrittenWithoutAQuestion() async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig)
        model.actions.setAudioRetention("sixHours")
        #expect(await eventually { rig.library.calls.count == 2 })
        #expect(rig.settings.audioRetention == .sixHours)
        #expect(model.state.confirmation == nil)
    }

    /// Halo cannot say what would go, so it erases nothing and says so.
    @Test func aCountThatFailsChangesNothing() async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig)
        rig.library.fail("count")
        model.actions.setTextRetention("thirtyDays")
        #expect(await eventually { model.state.shortenFailed })
        #expect(rig.settings.textRetention == .ninetyDays)
        #expect(model.state.textRetention == "ninetyDays")
        #expect(rig.library.calls.count == 1)
        rig.library.recover("count")
        model.actions.setTextRetention("thirtyDays")
        #expect(await eventually { rig.settings.textRetention == .thirtyDays })
        #expect(!model.state.shortenFailed)
    }

    // MARK: Delete All (D9)

    /// The scenario "Delete All while recording": the open conversation ends first and goes with the others.
    @Test(arguments: [false, true])
    func deleteAllEndsTheOpenConversationFirst(erasing: Bool) async {
        let rig = await AlwaysOnRig.recording()
        let model = Self.model(rig)
        rig.library.hold(erasing ? "eraseAll" : "trashAll")
        if erasing { model.actions.eraseAll() } else { model.actions.deleteAll() }
        #expect(await eventually { rig.library.calls == [erasing ? .eraseAll : .trashAll] })
        #expect(rig.recorders[0].stops == 1)
        #expect(rig.recorders.count == 1, "A new conversation could open during the deletion")
        rig.library.release(erasing ? "eraseAll" : "trashAll")
        #expect(await eventually { rig.recorders.count == 2 })
        #expect(!model.state.deleteAllFailed)
    }

    @Test func aDeletionThatFailsSaysSo() async {
        let rig = AlwaysOnRig()
        let model = Self.model(rig)
        rig.library.fail("trashAll")
        model.actions.deleteAll()
        #expect(await eventually { model.state.deleteAllFailed })
        rig.library.recover("trashAll")
        model.actions.deleteAll()
        #expect(await eventually { !model.state.deleteAllFailed })
    }

    /// The pane's ids are the settings' raw values, in the same order and with the same words.
    @Test func thePickersOfferEveryStoredChoice() {
        #expect(AlwaysOnSettingsViewState.textOptions.map(\.id) == AlwaysOnTextRetention.allCases.map(\.rawValue))
        #expect(AlwaysOnSettingsViewState.textOptions.map(\.title) == AlwaysOnTextRetention.allCases.map(\.title))
        #expect(AlwaysOnSettingsViewState.audioOptions.map(\.id) == AlwaysOnAudioRetention.allCases.map(\.rawValue))
        #expect(AlwaysOnSettingsViewState.audioOptions.map(\.title) == AlwaysOnAudioRetention.allCases.map(\.title))
    }
}
