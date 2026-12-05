/// What kind of text target the focused element is (add-dictation design.md D8). It picks the
/// insertion route: only `native` gets an AX write, `terminal` gets shaped paste only, and
/// `chromium` apps get their AX tree enabled on activation.
public enum AppClass: String, Sendable, CaseIterable {
    case native, web, chromium, terminal, other

    /// Terminal apps by bundle id: paste only, never typing, never Return.
    public static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
    ]

    /// Framework bundle names in `Contents/Frameworks` that mark a Chromium or Electron app.
    public static let chromiumFrameworks: Set<String> = [
        "Electron Framework.framework",
        "Chromium Embedded Framework.framework",
        "Google Chrome Framework.framework",
        "Brave Browser Framework.framework",
        "Microsoft Edge Framework.framework",
    ]

    /// Pure classification, in the D8 order: terminal, chromium, web, native, other.
    /// - Parameters:
    ///   - bundleID: the target app's bundle id.
    ///   - frameworks: the names in the app's `Contents/Frameworks` directory.
    ///   - role: the focused element's `AXRole`.
    ///   - subrole: the focused element's `AXSubrole`.
    ///   - selectedTextSettable: whether `kAXSelectedTextAttribute` is settable.
    ///   - hasWebAreaAncestor: whether an `AXWebArea` is among its first 8 ancestors.
    public static func classify(
        bundleID: String?,
        frameworks: some Sequence<String>,
        role: String?,
        subrole: String?,
        selectedTextSettable: Bool,
        hasWebAreaAncestor: Bool
    ) -> AppClass {
        if let bundleID, terminalBundleIDs.contains(bundleID) { return .terminal }
        if frameworks.contains(where: chromiumFrameworks.contains) { return .chromium }
        if hasWebAreaAncestor { return .web }
        if role == "AXTextArea" || role == "AXTextField", selectedTextSettable { return .native }
        return .other
    }
}
