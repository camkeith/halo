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
            names.map { name in (name: name, make: { @MainActor in NSWindow() }) }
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
