/// Which edition this build is (add-macos-testflight). Code that must not be linked uses `#if HALO_APP_STORE`;
/// everything else that differs reads this one constant.
public enum HaloEdition {
    /// The sandboxed edition for TestFlight and the Mac App Store. It has no Accessibility API and no Sparkle.
    public static let isAppStore: Bool = {
        #if HALO_APP_STORE
            true
        #else
            false
        #endif
    }()

    /// The login keychain service name for this edition (add-macos-testflight D8). Both editions may carry one bundle
    /// id, and login keychain items are not part of the sandbox container, so the store edition adds a suffix.
    /// The direct edition's name is `base` unchanged. Every `kSecAttrService` goes through here.
    public static func keychainService(_ base: String, isAppStore: Bool = isAppStore) -> String {
        isAppStore ? base + ".appstore" : base
    }
}
