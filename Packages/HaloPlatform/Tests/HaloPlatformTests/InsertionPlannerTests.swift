import CoreGraphics
import HaloPlatform
import Testing

struct InsertionPlannerTests {
    private func route(
        _ target: InsertionPlanner.Target,
        scope: ControlScope = .full,
        trusted: Bool = true,
        pasteKey: CGKeyCode? = 9,
        inputMode: Bool = false
    ) -> Route {
        InsertionPlanner.route(target: target, scope: scope, trusted: trusted, pasteKey: pasteKey, inputMode: inputMode)
    }

    @Test func aSecureFieldIsRefused() {
        #expect(route(.focused(.native, secure: true)) == .refused)
    }

    @Test(arguments: ControlScope.allCases)
    func secureBeatsEverything(scope: ControlScope) {
        #expect(route(.focused(.terminal, secure: true), scope: scope, trusted: false, pasteKey: nil) == .refused)
    }

    @Test func notGrantedCopies() {
        #expect(route(.focused(.native, secure: false), scope: .notGranted) == .clipboardOnly(.typingOff))
        #expect(route(.noFocusedElement, scope: .notGranted) == .clipboardOnly(.typingOff))
    }

    @Test func chosenAppsUntrustedCopies() {
        #expect(
            route(.focused(.native, secure: false), scope: .chosenAppsOnly, trusted: false)
                == .clipboardOnly(.appNotAllowed))
    }

    @Test func chosenAppsTrustedProceeds() {
        #expect(route(.focused(.web, secure: false), scope: .chosenAppsOnly, trusted: true) == .paste(keyCode: 9))
    }

    @Test func untrustedIsIgnoredOutsideChosenApps() {
        #expect(route(.focused(.web, secure: false), scope: .full, trusted: false) == .paste(keyCode: 9))
    }

    @Test func apiDisabledCopies() {
        #expect(route(.apiDisabled) == .clipboardOnly(.appNotAllowed))
    }

    @Test func noFocusedElementCopies() {
        #expect(route(.noFocusedElement) == .clipboardOnly(.noTextField))
    }

    @Test func nativeWritesThenPastes() {
        #expect(route(.focused(.native, secure: false)) == .axWrite(fallback: .paste(keyCode: 9)))
        #expect(route(.focused(.native, secure: false)).code == "axWrite")
    }

    @Test func nativeWithoutPasteKeyWritesThenTypes() {
        #expect(route(.focused(.native, secure: false), pasteKey: nil) == .axWrite(fallback: .typing))
    }

    @Test(arguments: [AppClass.web, .chromium, .terminal, .other])
    func aPasteKeyPastes(appClass: AppClass) {
        #expect(route(.focused(appClass, secure: false), pasteKey: 47) == .paste(keyCode: 47))
    }

    @Test func anInputModeStillPastes() {
        #expect(route(.focused(.web, secure: false), inputMode: true) == .paste(keyCode: 9))
    }

    @Test func noPasteKeyTypesOutsideTerminals() {
        #expect(route(.focused(.web, secure: false), pasteKey: nil) == .typing)
        #expect(route(.focused(.other, secure: false), pasteKey: nil).code == "typing")
    }

    @Test func noPasteKeyInATerminalCopies() {
        #expect(route(.focused(.terminal, secure: false), pasteKey: nil) == .clipboardOnly(.couldNotType))
    }

    @Test func noPasteKeyWithAnInputModeCopies() {
        #expect(route(.focused(.web, secure: false), pasteKey: nil, inputMode: true) == .clipboardOnly(.couldNotType))
        #expect(
            route(.focused(.native, secure: false), pasteKey: nil, inputMode: true)
                == .axWrite(fallback: .clipboardOnly(.couldNotType)))
    }

    @Test func codes() {
        #expect(Route.refused.code == "refused")
        #expect(Route.clipboardOnly(.noTextField).code == "clipboardOnly")
        #expect(Route.paste(keyCode: 9).code == "paste")
    }
}
