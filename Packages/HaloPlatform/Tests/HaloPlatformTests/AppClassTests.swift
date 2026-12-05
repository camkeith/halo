import HaloPlatform
import Testing

struct AppClassTests {
    private func classify(
        bundleID: String? = "com.example.app",
        frameworks: [String] = [],
        role: String? = "AXTextArea",
        subrole: String? = nil,
        settable: Bool = true,
        webArea: Bool = false
    ) -> AppClass {
        AppClass.classify(
            bundleID: bundleID, frameworks: frameworks, role: role, subrole: subrole,
            selectedTextSettable: settable, hasWebAreaAncestor: webArea)
    }

    @Test(arguments: [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
    ])
    func eachTerminalIsTerminal(bundleID: String) {
        #expect(classify(bundleID: bundleID) == .terminal)
    }

    @Test(arguments: [
        "Electron Framework.framework", "Chromium Embedded Framework.framework",
        "Google Chrome Framework.framework", "Brave Browser Framework.framework",
        "Microsoft Edge Framework.framework",
    ])
    func eachChromiumFrameworkIsChromium(framework: String) {
        #expect(classify(frameworks: ["Sparkle.framework", framework], webArea: true) == .chromium)
    }

    @Test func aWebAreaWinsOverNative() {
        #expect(classify(role: "AXTextArea", settable: true, webArea: true) == .web)
    }

    @Test func textEditLikeFactsAreNative() {
        #expect(classify(bundleID: "com.apple.TextEdit", role: "AXTextArea") == .native)
        #expect(classify(bundleID: "com.apple.TextEdit", role: "AXTextField") == .native)
    }

    @Test func aTextRoleWithoutSettableSelectionIsOther() {
        #expect(classify(role: "AXTextArea", settable: false) == .other)
    }

    @Test func otherRolesAndNoElementAreOther() {
        #expect(classify(role: "AXButton") == .other)
        #expect(classify(role: nil, settable: false) == .other)
    }

    @Test func aTerminalWinsOverEverything() {
        #expect(
            classify(bundleID: "com.apple.Terminal", frameworks: ["Electron Framework.framework"], webArea: true)
                == .terminal)
    }
}
