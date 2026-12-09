#if DEBUG
    import AppKit
    import Testing
    @testable import Halo

    @MainActor
    struct WindowSnapshotGeometryTests {
        @Test func visibleDescendantsExtendTheCaptureUpToTheDisplayEdges() {
            let display = CGRect(x: -900, y: 120, width: 900, height: 700)
            let root = window(CGRect(x: -660, y: 350, width: 280, height: 240))
            let child = window(CGRect(x: -760, y: 240, width: 200, height: 390))
            let nested = window(CGRect(x: -940, y: 470, width: 230, height: 390))
            let hidden = window(CGRect(x: -300, y: 140, width: 280, height: 160))
            let unrelated = window(display)
            root.addChildWindow(child, ordered: .above)
            child.addChildWindow(nested, ordered: .above)
            root.addChildWindow(hidden, ordered: .above)
            defer {
                root.removeChildWindow(hidden)
                child.removeChildWindow(nested)
                root.removeChildWindow(child)
            }

            let capture = SnapshotGeometry.capture(root, on: display) { $0 !== hidden }
            #expect(capture.sourceRect == CGRect(x: 0, y: 0, width: 520, height: 580))
            #expect(capture.windows.count == 3)
            #expect(capture.windows.first === root)
            #expect(capture.windows.contains { $0 === child })
            #expect(capture.windows.contains { $0 === nested })
            #expect(!capture.windows.contains { $0 === hidden || $0 === unrelated })
        }

        @Test func anInBoundsChildKeepsTheExistingCaptureSizeAndOrigin() {
            let display = CGRect(x: -900, y: 120, width: 900, height: 700)
            let root = window(CGRect(x: -660, y: 350, width: 280, height: 240))
            let child = window(CGRect(x: -620, y: 380, width: 100, height: 100))
            root.addChildWindow(child, ordered: .above)
            defer { root.removeChildWindow(child) }

            let capture = SnapshotGeometry.capture(root, on: display) { _ in true }
            #expect(capture.sourceRect == CGRect(x: 240, y: 230, width: 280, height: 240))
            #expect(capture.windows.contains { $0 === child })
        }

        @Test func aRequiredPopoverMustBeOpenAndShareable() {
            #expect(!SnapshotGeometry.hasRequiredWindows([10], available: [10, 99], requiredChildCount: 1))
            #expect(!SnapshotGeometry.hasRequiredWindows([10, 20], available: [10, 99], requiredChildCount: 1))
            #expect(SnapshotGeometry.hasRequiredWindows([10, 20], available: [10, 20, 99], requiredChildCount: 1))
            #expect(!SnapshotGeometry.hasRequiredWindows([10, 20], available: [10, 20], requiredChildCount: 2))
            #expect(!SnapshotGeometry.hasRequiredWindows([10, 20, 30], available: [10, 20], requiredChildCount: 2))
            #expect(!SnapshotGeometry.hasRequiredWindows([10, 20, 30], available: [10, 30], requiredChildCount: 2))
            #expect(SnapshotGeometry.hasRequiredWindows([10, 20, 30], available: [10, 20, 30], requiredChildCount: 2))
            #expect(SnapshotGeometry.hasRequiredWindows([10, 20], available: [10], requiredChildCount: 0))
            #expect(!SnapshotGeometry.hasRequiredWindows([10, 20], available: [20], requiredChildCount: 0))
        }

        #if !SWIFT_PACKAGE
            @Test func aFixtureCanChooseItsPlacement() throws {
                let screen = try #require(NSScreen.main)
                let fixture = PlacedFixture(
                    contentRect: CGRect(x: 0, y: 0, width: 160, height: 100),
                    styleMask: .borderless, backing: .buffered, defer: true)
                fixture.isReleasedWhenClosed = false

                SnapshotGeometry.place(fixture, on: screen)

                #expect(fixture.placementScreen === screen)
                #expect(fixture.frame.origin == screen.visibleFrame.origin)
            }

            private final class PlacedFixture: NSWindow, SnapshotPlacement {
                var placementScreen: NSScreen?

                func place(on screen: NSScreen) {
                    placementScreen = screen
                    setFrameOrigin(screen.visibleFrame.origin)
                }
            }

        #endif

        private func window(_ frame: CGRect) -> NSWindow {
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
    }
#endif
