import Carbon.HIToolbox
import Testing

@testable import HaloPlatform

/// Mark Moment's chord belongs to Halo only while a meeting records (add-notch-meetings D14).
@MainActor @Suite struct MarkMomentShortcutTests {
    @Test func theChordIsHalosOnlyWhileRecording() {
        var log: [String] = []
        var press: (@MainActor () -> Void)?
        let shortcut = MarkMomentShortcut(
            registration: .init(
                register: {
                    press = $0
                    log.append("register")
                },
                unregister: {
                    press = nil
                    log.append("unregister")
                }), onPress: { log.append("mark") })
        #expect(log.isEmpty && !shortcut.isRegistered, "nothing at launch")
        shortcut.setRecording(false)
        #expect(log.isEmpty)
        shortcut.setRecording(true)
        shortcut.setRecording(true)
        press?()
        #expect(shortcut.isRegistered)
        shortcut.setRecording(false)
        shortcut.setRecording(false)
        press?()
        #expect(log == ["register", "mark", "unregister"])
    }

    /// `install()` registers every always-on action at launch; this one must not be among them, or Option-Command-B
    /// would never reach another app.
    @Test func launchDoesNotRegisterIt() {
        #expect(!LiveShortcuts.alwaysOn.contains(.markMoment))
        #expect(!LiveShortcuts.alwaysOn.contains(.quickAsk))
        #expect(!LiveShortcuts.alwaysOn.contains(.pauseDictation))
        #expect(LiveShortcuts.alwaysOn.contains(.recordMeeting))
        #expect(LiveShortcuts.alwaysOn.count == ShortcutAction.allCases.count - 3)
    }

    /// Onboarding's Shortcuts step probes every stored chord for another app's claim, so Halo's own registrations are
    /// off meanwhile, a recording meeting's Mark Moment included.
    @Test func theShortcutsStepSuspendsIt() {
        #expect(LiveShortcuts.suspended.contains(.markMoment))
        #expect(LiveShortcuts.suspended.contains(.quickAsk))
        #expect(Set(LiveShortcuts.suspended).isSuperset(of: LiveShortcuts.alwaysOn))
        #expect(!LiveShortcuts.suspended.contains(.pauseDictation), "`suspend` always leaves Pause off")
    }

    @Test func itsDefaultIsOptionCommandBAndNoOtherActionUsesIt() {
        let chord = SessionHotkey(keyCode: UInt32(kVK_ANSI_B), carbonModifiers: UInt32(optionKey | cmdKey))
        #expect(DictationShortcuts.defaultChords[.markMoment] == chord)
        #expect(DictationShortcuts.defaultChords.values.filter { $0 == chord }.count == 1)
        #expect(
            DictationShortcuts.refusal(for: chord, action: .openToday, others: DictationShortcuts.defaultChords)
                == "Halo already uses this shortcut for Mark moment.")
    }
}
