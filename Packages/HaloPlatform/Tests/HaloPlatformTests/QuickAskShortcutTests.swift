import Carbon.HIToolbox
import Foundation
import Testing

@testable import HaloPlatform

/// The Quick Ask chord (add-ask D12) with an injected registration probe and `UserDefaults(suiteName:)`: no test
/// touches a `KeyboardShortcuts.Name` or `UserDefaults.standard`.
@Suite @MainActor struct QuickAskShortcutTests {
    private final class Suite {
        let name = "halo.quickAsk.\(UUID().uuidString)"
        var defaults: UserDefaults { UserDefaults(suiteName: name)! }

        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    /// Records what the shortcut asked of `KeyboardShortcuts` and answers `isEnabled` as told.
    @MainActor private final class Probe {
        var registers = 0
        var unregisters = 0
        var handler: (@MainActor () -> Void)?
        var accepts = true
        var hasShortcut = true

        var registration: QuickAskRegistration {
            QuickAskRegistration(
                register: {
                    self.registers += 1
                    self.handler = $0
                },
                unregister: {
                    self.unregisters += 1
                    self.handler = nil
                },
                hasShortcut: { self.hasShortcut },
                isEnabled: { self.handler != nil && self.accepts && self.hasShortcut })
        }
    }

    private func shortcut(_ suite: Suite, _ probe: Probe, onPress: @escaping @MainActor () -> Void = {})
        -> QuickAskShortcut
    {
        QuickAskShortcut(
            state: QuickAskChordState(defaults: suite.defaults), registration: probe.registration, onPress: onPress)
    }

    @Test func notRegisteredBeforeSeen() {
        let suite = Suite()
        let probe = Probe()
        let quickAsk = shortcut(suite, probe)
        #expect(!quickAsk.state.seen)
        #expect(quickAsk.state.checked)
        quickAsk.apply()
        #expect(probe.registers == 0)
        #expect(!quickAsk.isRegistered)
        #expect(!quickAsk.quickAskChordRefused)
    }

    @Test func registeredAfterSeenAndAtTheNextLaunch() {
        let suite = Suite()
        let probe = Probe()
        var presses = 0
        let quickAsk = shortcut(suite, probe) { presses += 1 }
        quickAsk.rowSeen(checked: true)
        #expect(probe.registers == 1)
        #expect(quickAsk.isRegistered)
        #expect(!quickAsk.quickAskChordRefused)
        probe.handler?()
        #expect(presses == 1)

        let relaunch = Probe()
        let again = shortcut(suite, relaunch)
        #expect(again.state.seen)
        again.apply()
        #expect(relaunch.registers == 1)
        #expect(again.isRegistered)
    }

    @Test func uncheckedRowUnregisters() {
        let suite = Suite()
        let probe = Probe()
        let quickAsk = shortcut(suite, probe)
        quickAsk.rowSeen(checked: true)
        quickAsk.rowSeen(checked: false)
        #expect(probe.unregisters == 1)
        #expect(probe.handler == nil)
        #expect(!quickAsk.isRegistered)
        #expect(!quickAsk.quickAskChordRefused)
        #expect(suite.defaults.bool(forKey: QuickAskChordState.Key.seen))
        #expect(suite.defaults.object(forKey: QuickAskChordState.Key.checked) as? Bool == false)
    }

    @Test func probeReturningFalsePublishesRefused() {
        let suite = Suite()
        let probe = Probe()
        probe.accepts = false
        let quickAsk = shortcut(suite, probe)
        quickAsk.rowSeen(checked: true)
        #expect(probe.registers == 1)
        #expect(!quickAsk.isRegistered)
        #expect(quickAsk.quickAskChordRefused)

        // The owner records another shortcut that macOS accepts.
        probe.accepts = true
        quickAsk.apply()
        #expect(quickAsk.isRegistered)
        #expect(!quickAsk.quickAskChordRefused)
    }

    @Test func clearedShortcutIsNotRefused() {
        let suite = Suite()
        let probe = Probe()
        probe.hasShortcut = false
        let quickAsk = shortcut(suite, probe)
        quickAsk.rowSeen(checked: true)
        #expect(!quickAsk.isRegistered)
        #expect(!quickAsk.quickAskChordRefused)
    }

    @Test func dictationRecorderRefusesTheQuickAskChord() {
        let controlCommandK = SessionHotkey(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(controlKey | cmdKey))
        #expect(DictationShortcuts.defaultChords[.quickAsk] == controlCommandK)
        #expect(ShortcutAction.quickAsk.title == "Quick Ask")
        for action in ShortcutAction.allCases where action != .quickAsk {
            #expect(
                DictationShortcuts.refusal(
                    for: controlCommandK, action: action, others: DictationShortcuts.defaultChords)
                    == "Halo already uses this shortcut for Quick Ask.")
        }
    }
}
