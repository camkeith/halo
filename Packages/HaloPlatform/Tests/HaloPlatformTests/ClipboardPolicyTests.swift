import Foundation
import HaloPlatform
import Testing

struct ClipboardPolicyTests {
    private let macOS26Point1 = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)
    private let macOS27Point2 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)

    @Test(arguments: PasteboardAccess.allCases)
    func macOS26RestoresWithAnyBehavior(behavior: PasteboardAccess) {
        #expect(ClipboardPolicy.mayRestore(osVersion: macOS26Point1, accessBehavior: behavior))
    }

    @Test(arguments: [PasteboardAccess.ask, .default, .alwaysDeny])
    func macOS27Point2WithoutAllowDoesNotRestore(behavior: PasteboardAccess) {
        #expect(!ClipboardPolicy.mayRestore(osVersion: macOS27Point2, accessBehavior: behavior))
    }

    @Test func macOS27Point2WithAllowRestores() {
        #expect(ClipboardPolicy.mayRestore(osVersion: macOS27Point2, accessBehavior: .alwaysAllow))
    }
}
