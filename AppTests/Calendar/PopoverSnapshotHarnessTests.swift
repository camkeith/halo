import AppKit
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct PopoverSnapshotHarnessTests {
    @Test func realCalendarPopoverIsRegistered() {
        let matches = WindowSnapshot.windows.filter { $0.name == "calendar-popover-go-to-date-system" }
        #expect(matches.count == 1)
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        arguments: ["light", "dark"]
    )
    func capturesTheNativePopoverOutsideTheParentFrame(appearance: String) async throws {
        let name: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        let entry = try #require(WindowSnapshot.windows.first { $0.name == "calendar-popover-go-to-date-system" })
        let window = entry.make()
        defer { WindowSnapshot.dismiss(window) }
        let cleanup = try await WindowSnapshot.show(window, entry: entry, appearance: name)
        defer { cleanup?() }

        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        #expect(WindowSnapshot.keyStatus(window) == "true", "The parent or its popover must be key.")
        #expect(child.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name)
        let screen = try #require(window.screen)
        let frame = window.frame.union(child.frame).intersection(screen.frame)
        try #require(frame.contains(child.frame))
        try #require(!window.frame.contains(child.frame))
        let image = try await WindowSnapshot.capture(window, requiredChildCount: 1)
        #expect(image.width == Int(frame.width * window.backingScaleFactor))
        #expect(image.height == Int(frame.height * window.backingScaleFactor))
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func existingFinenessSnapshotKeepsItsDimensionsWithoutAChild() async throws {
        let entry = try #require(WindowSnapshot.windows.first { $0.name == "dictations-fineness-popover" })
        let window = entry.make()
        defer { WindowSnapshot.dismiss(window) }
        let cleanup = try await WindowSnapshot.show(window, entry: entry, appearance: .aqua)
        #expect(cleanup == nil)
        #expect(window.childWindows?.isEmpty != false)
        let image = try await WindowSnapshot.capture(window)
        #expect(image.width == Int(window.frame.width * window.backingScaleFactor))
        #expect(image.height == Int(window.frame.height * window.backingScaleFactor))
    }
}
