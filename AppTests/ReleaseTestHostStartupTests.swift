import AppKit
import Testing

@testable import Halo

@Suite @MainActor struct ReleaseTestHostStartupTests {
    @Test func hostedLaunchDoesNotStartLiveWork() throws {
        try #require(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        // Require the window created by the real launch callback, not a fresh delegate.
        try #require(delegate.mainWindowController != nil)
        #expect(delegate.liveStartupIsIdle)
    }
}
