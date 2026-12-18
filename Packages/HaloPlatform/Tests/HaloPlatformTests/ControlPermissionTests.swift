#if !HALO_APP_STORE
    import Foundation
    import HaloPlatform
    import Testing

    struct ControlPermissionTests {
        @Test func notTrustedIsNotGranted() {
            #expect(ControlPermission.scope(trusted: false, allAppsTrusted: nil) == .notGranted)
        }

        @Test func trustedWithoutTheTargetKeyIsFull() {
            #expect(ControlPermission.scope(trusted: true, allAppsTrusted: nil) == .full)
        }

        @Test func trustedForAllAppsIsFull() {
            #expect(ControlPermission.scope(trusted: true, allAppsTrusted: true) == .full)
        }

        @Test func trustedForChosenAppsIsChosenAppsOnly() {
            #expect(ControlPermission.scope(trusted: true, allAppsTrusted: false) == .chosenAppsOnly)
        }

        @Test(
            .enabled(
                if: !ProcessInfo.processInfo.isOperatingSystemAtLeast(
                    OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)),
                "the constants exist from macOS 27.3"))
        func constantsAreNilBefore27Point3() {
            #expect(ControlPermission.targetKey == nil)
            #expect(ControlPermission.allApplications == nil)
        }
    }
#endif
