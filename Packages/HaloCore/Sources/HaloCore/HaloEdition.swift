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
}
