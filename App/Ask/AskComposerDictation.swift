import AppKit
import HaloPlatform
import HaloUI

@MainActor enum AskComposerDictation {
    static func install(
        on controller: DictationController, main: @escaping () -> MainWindowController?,
        quickAsk: @escaping () -> QuickAskController?,
        isKey: @escaping @MainActor (NSWindow) -> Bool = { $0.isKeyWindow }
    ) {
        let app = FrontmostApp(
            pid: ProcessInfo.processInfo.processIdentifier, bundleID: Bundle.main.bundleIdentifier,
            name: "Halo", bundleURL: Bundle.main.bundleURL)
        controller.inProcessTarget = {
            if let panel = quickAsk(), panel.isPresented, isKey(panel.panel) {
                return target(panel.field, in: panel.panel, app: app, isKey: isKey)
            }
            guard let window = main(), let field = window.askComposerField, isKey(window.window) else { return nil }
            return target(field, in: window.window, app: app, isKey: isKey)
        }
    }

    private static func target(
        _ field: AskComposerFieldHandle, in window: NSWindow, app: FrontmostApp,
        isKey: @escaping @MainActor (NSWindow) -> Bool
    ) -> InProcessTarget? {
        guard field.window === window, let id = field.dictationFieldID else { return nil }
        return InProcessTarget(id: id, app: app) { [weak field, weak window] text, origins in
            guard let field, let window, field.window === window, isKey(window) else { return false }
            return field.insertDictation(text, origins: origins, into: id)
        }
    }
}
