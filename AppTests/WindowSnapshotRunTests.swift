#if DEBUG
    import AppKit
    import Testing

    @testable import Halo

    /// The snapshot run's entry filter, capture retry and failure line, without a screen (issue #170).
    @MainActor @Suite struct WindowSnapshotRunTests {
        private static let internalError = NSError(
            domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain",
            code: -3811
        )

        private func entries(_ names: String...) -> [WindowSnapshot.Entry] {
            names.map { name in WindowSnapshot.Entry(name: name, make: { @MainActor in NSWindow() }) }
        }

        @Test func noFilterArgumentSelectsEverything() throws {
            let arguments = ["Halo", "-HaloSnapshotWindows", "/tmp/out"]
            #expect(try WindowSnapshot.onlyPrefixes(in: arguments) == nil)
            let all = entries("main-window", "settings-about")
            #expect(try WindowSnapshot.select(all, only: nil).map(\.name) == ["main-window", "settings-about"])
        }

        @Test func filterSplitsOnCommasAndDropsEmptyItems() throws {
            let arguments = ["Halo", "-HaloSnapshotOnly", " settings-about, ,library-shipping ,", "-Other"]
            #expect(try WindowSnapshot.onlyPrefixes(in: arguments) == ["settings-about", "library-shipping"])
        }

        @Test(arguments: [
            ["Halo", "-HaloSnapshotOnly"],
            ["Halo", "-HaloSnapshotOnly", ""],
            ["-HaloSnapshotOnly", ", ,"],
        ])
        func emptyFilterIsRefused(arguments: [String]) {
            #expect(throws: WindowSnapshot.SnapshotError.emptyFilter) {
                try WindowSnapshot.onlyPrefixes(in: arguments)
            }
        }

        @Test func selectKeepsPrefixMatchesInRegistryOrder() throws {
            let all = entries(
                "main-window", "settings-about", "settings-about-license", "library-home", "settings-models"
            )
            let selected = try WindowSnapshot.select(all, only: ["settings-about", "main"])
            #expect(selected.map(\.name) == ["main-window", "settings-about", "settings-about-license"])
        }

        @Test func filterMatchingNothingIsRefused() {
            #expect(throws: WindowSnapshot.SnapshotError.noMatchingEntry) {
                try WindowSnapshot.select(entries("main-window"), only: ["setings"])
            }
        }

        @Test func everyRegisteredNameIsUnique() {
            let names = WindowSnapshot.windows.map(\.name)
            #expect(Set(names).count == names.count)
        }

        /// Every confirmation that deletes something opens in Halo's own sheet, never the system dialog, whose
        /// destructive button measured below 4.5:1 (issue #177).
        @Test(arguments: [
            "settings-models-remove", "settings-models-remove-speech", "settings-models-discard",
            "settings-models-remove-added",
            "dictations-list-delete", "dictations-detail-delete", "library-delete-immediately",
            "library-alert-empty-trash",
        ])
        func destructiveConfirmationsOpenHalosSheet(name: String) async throws {
            let entry = try #require(WindowSnapshot.windows.first { $0.name == name })
            let window = entry.make()
            window.animationBehavior = .none
            defer { WindowSnapshot.dismiss(window) }
            window.orderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(await eventually { window.attachedSheet != nil })
            let sheet = try #require(window.attachedSheet)
            #expect(!String(describing: type(of: sheet)).contains("Alert"), "\(type(of: sheet))")
        }

        @Test func movingADictationToTrashDoesNotOpenASheet() async throws {
            let entry = try #require(WindowSnapshot.windows.first { $0.name == "dictations-moved-to-trash" })
            let window = entry.make()
            window.animationBehavior = .none
            defer { WindowSnapshot.dismiss(window) }
            window.orderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            await Task.yield()
            #expect(window.attachedSheet == nil)
        }

        @Test func firstSuccessNeitherRetriesNorWaits() async throws {
            var waits: [Duration] = []
            var retries: [Int] = []
            let value = try await WindowSnapshot.retrying(
                delays: WindowSnapshot.captureRetryDelays,
                sleep: { waits.append($0) },
                beforeRetry: { attempt, _ in retries.append(attempt) },
                attempt: { 7 }
            )
            #expect(value == 7)
            #expect(waits.isEmpty)
            #expect(retries.isEmpty)
        }

        @Test func transientFailuresAreRetriedAfterEachDelay() async throws {
            var waits: [Duration] = []
            var retries: [Int] = []
            var calls = 0
            let value = try await WindowSnapshot.retrying(
                delays: [.milliseconds(500), .seconds(1)],
                sleep: { waits.append($0) },
                beforeRetry: { attempt, _ in retries.append(attempt) },
                attempt: {
                    calls += 1
                    if calls < 3 { throw Self.internalError }
                    return calls
                }
            )
            #expect(value == 3)
            #expect(retries == [2, 3])
            #expect(waits == [.milliseconds(500), .seconds(1)])
        }

        @Test func persistentFailureThrowsTheLastErrorAfterEveryAttempt() async {
            var calls = 0
            await #expect(throws: WindowSnapshot.SnapshotError.missingWindow) {
                try await WindowSnapshot.retrying(
                    delays: WindowSnapshot.captureRetryDelays,
                    sleep: { _ in },
                    beforeRetry: { _, _ in },
                    attempt: { () async throws -> Int in
                        calls += 1
                        if calls == 1 { throw Self.internalError }
                        throw WindowSnapshot.SnapshotError.missingWindow
                    }
                )
            }
            #expect(calls == WindowSnapshot.captureRetryDelays.count + 1)
            #expect(calls >= 3)
        }

        @Test func finalErrorIsNotRetried() async {
            var calls = 0
            await #expect(throws: WindowSnapshot.SnapshotError.attachedWindowClosed) {
                try await WindowSnapshot.retrying(
                    delays: WindowSnapshot.captureRetryDelays,
                    sleep: { _ in },
                    isFinal: { ($0 as? WindowSnapshot.SnapshotError) == .attachedWindowClosed },
                    beforeRetry: { _, _ in },
                    attempt: { () async throws -> Int in
                        calls += 1
                        throw WindowSnapshot.SnapshotError.attachedWindowClosed
                    }
                )
            }
            #expect(calls == 1)
        }

        /// A parent with one child window standing in for an entry's popover, never ordered on screen.
        private func windowWithPopover() throws -> (parent: NSWindow, popover: NSWindow) {
            let parent = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: true
            )
            let popover = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: true)
            parent.addChildWindow(popover, ordered: .above)
            try #require(parent.childWindows?.contains { $0 === popover } == true)
            return (parent, popover)
        }

        private static func image() throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try #require(context.makeImage())
        }

        /// Issue #170 review: a transient popover that closed during a failed capture is not captured without it.
        @Test func retryFailsTheEntryWhenItsPopoverClosed() async throws {
            let (parent, popover) = try windowWithPopover()
            let image = try Self.image()
            var captures = 0
            var reshows = 0
            do {
                _ = try await WindowSnapshot.captureAppearance(
                    parent,
                    file: "dictations-replacement-popover-light.png",
                    capture: { _ in
                        captures += 1
                        if captures == 1 {
                            // Halo lost focus during the capture, so the transient popover closed.
                            parent.removeChildWindow(popover)
                            throw Self.internalError
                        }
                        return image
                    },
                    reshow: { _ in reshows += 1 },
                    sleep: { _ in }
                )
                Issue.record("the retry captured the window without its popover")
            } catch let failure as WindowSnapshot.CaptureFailure {
                #expect(failure.file == "dictations-replacement-popover-light.png")
                #expect(failure.attempts == 2)
                #expect((failure.underlying as? WindowSnapshot.SnapshotError) == .attachedWindowClosed)
                #expect(
                    WindowSnapshot.describe(failure)
                        == "dictations-replacement-popover-light.png: SnapshotError.attachedWindowClosed after 2 attempts"
                )
            }
            #expect(captures == 1)
            #expect(reshows == 1)
        }

        @Test func retryWithThePopoverStillOpenCaptures() async throws {
            let (parent, _) = try windowWithPopover()
            let image = try Self.image()
            var captures = 0
            let captured = try await WindowSnapshot.captureAppearance(
                parent,
                file: "dictations-replacement-popover-dark.png",
                capture: { _ in
                    captures += 1
                    if captures == 1 { throw Self.internalError }
                    return image
                },
                reshow: { _ in },
                sleep: { _ in }
            )
            #expect(captures == 2)
            #expect(captured.image.width == 1)
        }

        @Test func failureLineNamesTheEntryAndTheError() {
            let failure = WindowSnapshot.CaptureFailure(
                file: "library-shipping-loading-light.png",
                attempts: 3,
                underlying: Self.internalError
            )
            #expect(
                WindowSnapshot.describe(failure)
                    == "library-shipping-loading-light.png: NSError com.apple.ScreenCaptureKit.SCStreamErrorDomain -3811"
                    + " after 3 attempts"
            )
        }
    }
#endif
