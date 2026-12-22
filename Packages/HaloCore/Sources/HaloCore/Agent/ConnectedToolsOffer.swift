/// Whether this build offers connected tools (add-agent-tools D11 to D13). Off: Settings shows no Connected tools, Ask
/// offers none, and nothing here contacts a server or starts a program.
public enum ConnectedToolsOffer {
    /// On once the runner calls `MCPHost` and tasks 5.9 and 5.10 have passed.
    public static let isEnabled = false

    /// The macOS versions on which a person ran task 7.3: a program must not get Halo's microphone or open its library.
    static let checkedForPrograms: Set<Int> = []

    /// Programs need a macOS version that was checked, and the direct edition: the store's sandbox cannot start them.
    public static func programs(
        macOS major: Int, isAppStore: Bool = HaloEdition.isAppStore, checked: Set<Int>? = nil
    ) -> Bool {
        !isAppStore && (checked ?? checkedForPrograms).contains(major)
    }

    /// Sign-in needs a listener on this Mac, which the store edition's sandbox does not allow.
    public static func signIn(isAppStore: Bool = HaloEdition.isAppStore) -> Bool { !isAppStore }
}
