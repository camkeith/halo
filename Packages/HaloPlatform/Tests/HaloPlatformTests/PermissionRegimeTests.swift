import Foundation
import HaloPlatform
import Testing

struct PermissionRegimeTests {
    private func regime(_ major: Int, _ minor: Int, _ patch: Int = 0) -> PermissionRegime {
        PermissionRegime(
            osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
    }

    @Test func macOS26IsAccessibility() {
        #expect(regime(26, 0) == .accessibility)
        #expect(regime(26, 1) == .accessibility)
    }

    @Test func macOS27EarlyIsDeviceControl() {
        #expect(regime(27, 0) == .deviceControl)
        #expect(regime(27, 2, 1) == .deviceControl)
    }

    @Test func macOS27Point3AndLaterIsProtectionOverride() {
        #expect(regime(27, 3) == .protectionOverride)
        #expect(regime(27, 4) == .protectionOverride)
        #expect(regime(28, 0) == .protectionOverride)
    }

    @Test func listNames() {
        #expect(PermissionRegime.accessibility.typingListName == "Accessibility")
        #expect(PermissionRegime.deviceControl.typingListName == "Device Control and Data Access")
        #expect(PermissionRegime.protectionOverride.typingListName == "System & App Protection Override")
    }

    @Test func logCodesAreCaseNames() {
        #expect(PermissionRegime.allCases.map(\.logCode) == ["accessibility", "deviceControl", "protectionOverride"])
    }
}
