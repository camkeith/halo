import HaloCore
import Testing

@Suite struct AlwaysOnStateTests {
    static let automatic = PauseReason.allCases.filter { !$0.isOwnerReason }

    @Test func offIsItsOwnState() {
        #expect(!AlwaysOnState.off.isOn)
        #expect(AlwaysOnState.recording.isOn)
        #expect(AlwaysOnState.paused([.locked]).isOn)
        #expect(AlwaysOnState.on([]) == .recording)
        #expect(AlwaysOnState.off.pausedByOwner() == .off)
        #expect(AlwaysOnState.off.resumedByOwner() == .off)
        for reason in PauseReason.allCases {
            #expect(AlwaysOnState.off.setting(reason, active: true) == .off)
        }
    }

    @Test func precedenceOrderIsPinned() {
        #expect(
            PauseReason.allCases.map(\.rawValue) == [
                "restartNeedsResume", "owner", "meeting", "callOnSpeakers", "locked", "displayAsleep", "asleep",
                "sessionInactive", "lidClosed", "secureInput", "bluetoothMicrophone", "microphoneUnavailable",
                "speechUnavailable", "diskLow", "batteryLow", "libraryUnavailable",
            ])
        #expect(PauseReason.allCases.filter(\.isOwnerReason) == [.restartNeedsResume, .owner])
    }

    @Test func theShownReasonFollowsTheOrder() {
        // Adding the reasons from last to first, the shown one is always the earliest present.
        var state = AlwaysOnState.recording
        for reason in Self.automatic.reversed() {
            state = state.setting(reason, active: true)
            #expect(state.shownReason == reason)
        }
        state = state.pausedByOwner()
        #expect(state.shownReason == .owner)
        let restored = AlwaysOnState.restored(
            isOn: true, ownerPaused: true, ranCleanly: false, automatic: Set(Self.automatic))
        #expect(restored.shownReason == .restartNeedsResume)
        #expect(restored.reasonCodes == PauseReason.allCases.map(\.code))
    }

    @Test func eachReasonHasWords() {
        #expect(PauseReason.owner.words == "Paused")
        #expect(PauseReason.restartNeedsResume.words == "Paused after Halo quit unexpectedly")
        #expect(PauseReason.meeting.words == "Paused during your meeting")
        #expect(PauseReason.callOnSpeakers.words == "Paused during a call on speakers")
        #expect(PauseReason.locked.words == "Paused while your Mac is locked")
        #expect(PauseReason.displayAsleep.words == "Paused while your display is asleep")
        #expect(PauseReason.asleep.words == "Paused while your Mac is asleep")
        #expect(PauseReason.sessionInactive.words == "Paused while your login session isn't active")
        #expect(PauseReason.lidClosed.words == "Paused while the lid is closed")
        #expect(PauseReason.secureInput.words == "Paused while an app has secure typing on, as password fields do")
        #expect(
            PauseReason.bluetoothMicrophone.words == "Paused: a Bluetooth microphone would lower your sound quality")
        #expect(PauseReason.microphoneUnavailable.words == "Paused: no microphone")
        #expect(PauseReason.speechUnavailable.words == "Paused: speech recognition isn't ready")
        #expect(PauseReason.diskLow.words == "Paused: your Mac is almost out of space")
        #expect(PauseReason.batteryLow.words == "Paused to save your Mac's battery")
        #expect(PauseReason.libraryUnavailable.words == "Paused: Halo can't open your library")
        let words = PauseReason.allCases.map(\.words)
        #expect(Set(words).count == words.count)
        for text in words {
            #expect(text.hasPrefix("Paused"))
            #expect(!text.contains("\u{2014}"))
        }
        #expect(AlwaysOnState.recording.words == nil)
        #expect(AlwaysOnState.paused([.diskLow, .locked]).words == "Paused while your Mac is locked")
    }

    @Test func anAutomaticReasonEndingKeepsTheOwnersPause() {
        for reason in Self.automatic {
            let state = AlwaysOnState.recording.pausedByOwner().setting(reason, active: true)
            #expect(state == .paused([.owner, reason]))
            #expect(state.setting(reason, active: false) == .paused([.owner]))
        }
    }

    @Test func aMeetingEndingDuringAnOwnerPauseStaysPaused() {
        let state = AlwaysOnState.recording.setting(.meeting, active: true).pausedByOwner()
        #expect(state.shownReason == .owner)
        #expect(state.setting(.meeting, active: false) == .paused([.owner]))
        #expect(state.setting(.meeting, active: false).resumedByOwner() == .recording)
    }

    @Test func resumeLeavesAutomaticReasons() {
        let state = AlwaysOnState.recording.setting(.locked, active: true).pausedByOwner()
        #expect(state.resumedByOwner() == .paused([.locked]))
        #expect(state.resumedByOwner().setting(.locked, active: false) == .recording)
    }

    @Test func restartNeedsResumeClearsOnlyThroughResumeByOwner() {
        let state = AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: false, automatic: [])
        #expect(state == .paused([.restartNeedsResume]))
        #expect(state.setting(.restartNeedsResume, active: false) == state)
        #expect(state.setting(.owner, active: false) == state)
        for reason in Self.automatic {
            #expect(state.setting(reason, active: true).setting(reason, active: false) == state)
        }
        #expect(state.pausedByOwner().setting(.owner, active: false) == .paused([.restartNeedsResume, .owner]))
        #expect(state.resumedByOwner() == .recording)
        #expect(state.offeredAction == .resumeByClick)
    }

    @Test func ownerReasonsNeverComeFromSetting() {
        #expect(AlwaysOnState.recording.setting(.owner, active: true) == .recording)
        #expect(AlwaysOnState.recording.setting(.restartNeedsResume, active: true) == .recording)
        #expect(AlwaysOnState.turnedOn(automatic: [.owner, .restartNeedsResume, .locked]) == .paused([.locked]))
    }

    @Test func restoringAtLaunch() {
        #expect(AlwaysOnState.restored(isOn: false, ownerPaused: true, ranCleanly: false, automatic: [.locked]) == .off)
        #expect(AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: true, automatic: []) == .recording)
        #expect(
            AlwaysOnState.restored(isOn: true, ownerPaused: true, ranCleanly: true, automatic: [.diskLow])
                == .paused([.owner, .diskLow]))
        // A crash while a meeting had paused it also waits for Resume.
        #expect(
            AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: false, automatic: [.meeting])
                == .paused([.restartNeedsResume, .meeting]))
    }

    @Test func offeredActions() {
        #expect(AlwaysOnState.recording.offeredAction == nil)
        #expect(AlwaysOnState.off.offeredAction == nil)
        #expect(AlwaysOnState.paused([.owner, .meeting]).offeredAction == .resume)
        #expect(AlwaysOnState.paused([.owner, .restartNeedsResume]).offeredAction == .resumeByClick)
        for reason in Self.automatic {
            #expect(AlwaysOnState.paused([reason]).offeredAction == .resumesByItself)
        }
    }

    @Test func codes() {
        #expect(AlwaysOnState.off.code == "off")
        #expect(AlwaysOnState.recording.code == "recording")
        #expect(AlwaysOnState.paused([.locked]).code == "paused")
        #expect(AlwaysOnState.paused([.diskLow, .owner, .locked]).reasonCodes == ["owner", "locked", "diskLow"])
    }

    /// D4: the store edition does not offer Always-on, since it has no lock signal it may use; a stored intent
    /// restores to Off there.
    @Test func theStoreEditionDoesNotOfferIt() {
        #expect(AlwaysOnState.isOffered(isAppStore: false))
        #expect(!AlwaysOnState.isOffered(isAppStore: true))
        #expect(
            AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: true, automatic: [], offered: false)
                == .off)
        #expect(
            AlwaysOnState.restored(isOn: true, ownerPaused: false, ranCleanly: true, automatic: [], offered: true)
                == .recording)
        #if HALO_APP_STORE
            #expect(!AlwaysOnState.isOffered())
        #else
            #expect(AlwaysOnState.isOffered())
        #endif
    }
}
