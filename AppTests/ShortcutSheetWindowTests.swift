import AppKit
import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Help › Keyboard Shortcuts as a whole window (add-onboarding-shortcuts D12, task 8.1): its title and chrome, one
/// window however often it opens, the rebuild after a recorder saves a chord or a setting changes, and Change
/// Shortcuts…. Fixed settings in a private defaults suite and a fixed `ShortcutLookup`; no test reads
/// KeyboardShortcuts or the real defaults.
@Suite @MainActor struct ShortcutSheetWindowTests {
    /// What the sheet reads: the settings, and the recorded chords a recorder would change.
    @MainActor final class World {
        let settings: DictationSettings
        var menuKeys: [ShortcutAction: MenuKeyEquivalent] = [
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
        ]
        var settingsTabs: [String] = []

        init() {
            let suite = "ShortcutSheetWindowTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            settings = DictationSettings(defaults: defaults, globe: { .doNothing })
        }

        func controller() -> ShortcutSheetWindowController {
            ShortcutSheetWindowController(
                makeSheet: { [unowned self] in
                    ShortcutSheetInputs.make(
                        settings: settings, globeActs: false, lookup: .fixed(menuKeys: menuKeys), registry: .shipping)
                },
                showSettings: { [unowned self] in settingsTabs.append($0) })
        }
    }

    private static func row(_ sheet: ShortcutSheet, _ id: String) -> [[String]]? {
        sheet.dictation.first { $0.id == id }?.caps.map { $0.map(\.label) }
    }

    @Test func titleAndChrome() throws {
        let world = World()
        let controller = world.controller()
        controller.show()
        let window = try #require(controller.window)
        defer { WindowSnapshot.dismiss(window) }
        #expect(window.title == "Keyboard Shortcuts")
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.titlebarAppearsTransparent)
        #expect(window.frame.width == ShortcutSheetWindowController.width)
        #expect(window.frame.height <= ShortcutSheetWindowController.maxHeight)
        // The content runs under the titlebar: the content view fills the whole frame.
        let content = try #require(window.contentView)
        #expect(abs(content.frame.height - window.frame.height) <= 0.5)
    }

    @Test func secondShowReusesTheWindow() throws {
        let world = World()
        let controller = world.controller()
        controller.show()
        let first = try #require(controller.window)
        defer { WindowSnapshot.dismiss(first) }
        controller.show()
        #expect(controller.window === first)
        #expect(NSApp.windows.filter { $0.title == "Keyboard Shortcuts" && $0.isVisible }.count == 1)
    }

    @Test func recordedChordRefreshesThePasteLastRow() throws {
        let world = World()
        let controller = world.controller()
        controller.show()
        defer { controller.window.map(WindowSnapshot.dismiss) }
        #expect(Self.row(controller.sheet, "pasteLastTranscript") == [["control", "command", "V"]])
        world.menuKeys[.pasteLastTranscript] = MenuKeyEquivalent(keyEquivalent: "p", modifierMask: [.option, .command])
        controller.shortcutsDidChange()
        #expect(Self.row(controller.sheet, "pasteLastTranscript") == [["option", "command", "P"]])
        world.menuKeys[.pasteLastTranscript] = nil
        controller.shortcutsDidChange()
        #expect(controller.sheet.dictation.first { $0.id == "pasteLastTranscript" }?.notSet == true)
    }

    /// Reset Settings puts recorded chords back with no recorder's `onChange` and, when every setting was already at
    /// its default, no observed settings change, so the app refreshes an open Keyboard Shortcuts window itself.
    @Test func resetSettingsRefreshesTheOpenWindow() {
        let world = World()
        let controller = world.controller()
        let delegate = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        delegate.shortcutSheetController = controller
        #expect(Self.row(controller.sheet, "pasteLastTranscript") == [["control", "command", "V"]])
        world.menuKeys[.pasteLastTranscript] = MenuKeyEquivalent(keyEquivalent: "p", modifierMask: [.option, .command])
        delegate.settingsDidReset(history: HistorySettingsModel(settings: temporaryHistorySettings()))
        #expect(Self.row(controller.sheet, "pasteLastTranscript") == [["option", "command", "P"]])
    }

    @Test func changedSettingRefreshesTheSheet() async throws {
        let world = World()
        let controller = world.controller()
        controller.show()
        defer { controller.window.map(WindowSnapshot.dismiss) }
        #expect(Self.row(controller.sheet, "hold") == [["fn"]])
        world.settings.key = .rightCommand
        // The observation rebuilds on the main actor after the change.
        let keyDeadline = ContinuousClock.now + waitLimit(.seconds(5))
        while Self.row(controller.sheet, "hold") != [["right command"]], ContinuousClock.now < keyDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(Self.row(controller.sheet, "hold") == [["right command"]])
        world.settings.keyBehavior = .tap
        let tapDeadline = ContinuousClock.now + waitLimit(.seconds(5))
        while controller.sheet.dictation.first?.label != "Tap to start and stop", ContinuousClock.now < tapDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.sheet.dictation.first?.label == "Tap to start and stop")
    }

    @Test func changeShortcutsOpensSettingsOnDictation() {
        let world = World()
        let controller = world.controller()
        controller.changeShortcuts()
        #expect(world.settingsTabs == ["Dictation"])
    }

    /// A short sheet sizes the window to its content; the shipping sheet, with every window row, is taller than
    /// 640 pt, so the window stops there and scrolls (D12).
    @Test func fixedWindowFitsItsSheet() throws {
        let world = World()
        let full = ShortcutSheetInputs.make(
            settings: world.settings, globeActs: false, lookup: .fixed(menuKeys: world.menuKeys), registry: .shipping)
        let short = ShortcutSheet(dictation: full.dictation, window: [], menuSubtitle: full.menuSubtitle)
        let shortWindow = ShortcutSheetWindowController.makeWindow(sheet: short)
        defer { WindowSnapshot.dismiss(shortWindow) }
        #expect(shortWindow.title == "Keyboard Shortcuts")
        #expect(shortWindow.frame.width == ShortcutSheetWindowController.width)
        #expect(shortWindow.frame.height < ShortcutSheetWindowController.maxHeight)
        #expect(shortWindow.frame.height > 200)
        let fullWindow = ShortcutSheetWindowController.makeWindow(sheet: full)
        defer { WindowSnapshot.dismiss(fullWindow) }
        #expect(fullWindow.frame.width == ShortcutSheetWindowController.width)
        #expect(fullWindow.frame.height > shortWindow.frame.height)
        #expect(fullWindow.frame.height <= ShortcutSheetWindowController.maxHeight)
    }
}
