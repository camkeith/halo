/// The route decision and the bundle id lists (add-dictation-cleanup D8). The lists live here so the app and the HaloML
/// harness use the same data.
public enum CleanupRouting {
    /// Transcripts with more words than this take the rules route, so a long release stays inside the budget.
    public static let modelWordLimit = 40
    /// The service's deadline for one model request, on every Mac.
    public static let deadlineMilliseconds = 250

    /// Terminal apps by bundle id: paste only, never typing, never Return, and always rules-only cleanup.
    public static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
    ]

    /// Mail apps whose dictations get `[Context: email]`.
    public static let emailBundleIDs: Set<String> = [
        "com.apple.mail",
        "com.microsoft.Outlook",
        "com.readdle.smartemail-Mac",
        "com.mimestream.Mimestream",
        "com.superhuman.electron",
    ]

    /// Terminals and code editors: the model never rewrites what is said there.
    public static let defaultRulesOnlyBundleIDs: Set<String> = terminalBundleIDs.union([
        "com.apple.dt.Xcode",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed",
        "com.exafunction.windsurf",
        "com.sublimetext.4",
        "com.panic.Nova",
        "com.jetbrains.intellij",
        "com.jetbrains.pycharm",
        "com.jetbrains.WebStorm",
        "com.jetbrains.goland",
        "com.jetbrains.CLion",
        "com.jetbrains.rider",
        "com.google.android.studio",
    ])

    /// A terminal always counts; any other app counts when it is in the user's effective list.
    public static func isRulesOnly(bundleID: String?, effectiveList: Set<String>) -> Bool {
        guard let bundleID else { return false }
        return terminalBundleIDs.contains(bundleID) || effectiveList.contains(bundleID)
    }

    /// The D8 table, first match wins: off, rules-only app, Low Power Mode, a language other than English, more than
    /// `modelWordLimit` words, otherwise the model.
    public static func route(
        enabled: Bool, language: DictationLanguage, rulesOnlyApp: Bool, lowPower: Bool, words: Int
    ) -> (route: CleanupRoute, reason: CleanupReason) {
        if !enabled { return (.none, .off) }
        if rulesOnlyApp { return (.rules, .rulesOnlyApp) }
        if lowPower { return (.rules, .lowPower) }
        if language != .en { return (.rules, .language) }
        if words > modelWordLimit { return (.rules, .tooLong) }
        return (.model, .none)
    }

    /// Whitespace-separated words, as the route counts them.
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}
