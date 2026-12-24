import CoreAudio
import Darwin
import Synchronization
import Testing

@testable import HaloPlatform

/// Call detection on a fake process list and a manual clock (add-meeting-capture D12, D22): no Core Audio listener,
/// no EventKit and no wall-clock wait.
@Suite struct CallDetectorTests {
    /// Seconds that move only when the test sets them, a wait that only cancellation ends, and the calendar answer.
    final class Harness: Sendable {
        let list = FakeProcessList()
        let time = Mutex(0.0)
        let queries = Mutex(0)
        let linked: Bool

        init(linked: Bool = false) {
            self.linked = linked
        }

        func detector(ownPID: pid_t = 1) -> CallDetector {
            CallDetector(
                source: list, ownPID: ownPID, headphones: { true },
                linkedEventInProgress: { [self] in
                    queries.withLock { $0 += 1 }
                    return linked
                },
                appName: { _ in "Call App" },
                now: { [self] in time.withLock { $0 } },
                wait: { _ in
                    // Woken only by cancellation: the test drives every refresh itself.
                    try? await Task.sleep(for: .seconds(86_400))
                })
        }

        func at(_ seconds: Double) { time.withLock { $0 = seconds } }
    }

    @Test func haloItself() async {
        let harness = Harness()
        let detector = harness.detector(ownPID: 4242)
        harness.list.set([FakeProcessList.process("io.github.camkeith.halo.dev", pid: 4242, input: true, output: true)])
        await detector.refresh()
        harness.at(10)
        await detector.refresh()
        let activity = await detector.activity
        #expect(activity.input.isEmpty)
        #expect(activity.inputAndOutput.isEmpty)
        #expect(activity.candidates.isEmpty)
        #expect(harness.queries.withLock { $0 } == 0)
    }

    @Test func zoomStartsACall() async {
        let harness = Harness()
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("us.zoom.xos", pid: 70, input: true, output: true)])
        await detector.refresh()
        #expect(await detector.activity.candidates.isEmpty)
        #expect(await detector.activity.inputAndOutput.map(\.pid) == [70])
        #expect(await detector.nextWake == 5)

        harness.at(4.9)
        await detector.refresh()
        #expect(await detector.activity.candidates.isEmpty)

        harness.at(5)
        await detector.refresh()
        let activity = await detector.activity
        #expect(activity.candidates == [CallCandidate(pid: 70, appID: "us.zoom.xos", name: "Zoom", byCalendar: false)])
        #expect(await detector.nextWake == nil)
        #expect(activity.headphones)
        #expect(harness.queries.withLock { $0 } == 0)
    }

    @Test func aShortMicUse() async {
        let harness = Harness()
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("com.google.Chrome.helper", pid: 80, input: true)])
        await detector.refresh()
        harness.at(3)
        harness.list.set([FakeProcessList.process("com.google.Chrome.helper", pid: 80)])
        await detector.refresh()
        harness.at(10)
        await detector.refresh()
        let activity = await detector.activity
        #expect(activity.candidates.isEmpty)
        #expect(activity.input.isEmpty)
        #expect(harness.queries.withLock { $0 } == 0)
    }

    @Test func aRestartedInputCountsFromItsNewStart() async {
        let harness = Harness()
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("us.zoom.xos", pid: 70, input: true)])
        await detector.refresh()
        harness.at(4)
        harness.list.set([FakeProcessList.process("us.zoom.xos", pid: 70)])
        await detector.refresh()
        harness.at(6)
        harness.list.set([FakeProcessList.process("us.zoom.xos", pid: 70, input: true)])
        await detector.refresh()
        harness.at(10)
        await detector.refresh()
        #expect(await detector.activity.candidates.isEmpty)
        harness.at(11)
        await detector.refresh()
        #expect(await detector.activity.candidates.map(\.pid) == [70])
    }

    @Test func unknownAppDuringALinkedEvent() async {
        let harness = Harness(linked: true)
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("com.example.calls", pid: 90, input: true)])
        await detector.refresh()
        harness.at(5)
        // Two refreshes at once, as two listener callbacks would start them: still one calendar read.
        async let first: Void = detector.refresh()
        async let second: Void = detector.refresh()
        _ = await (first, second)
        harness.at(30)
        await detector.refresh()
        let activity = await detector.activity
        #expect(
            activity.candidates == [
                CallCandidate(pid: 90, appID: "com.example.calls", name: "Call App", byCalendar: true)
            ])
        #expect(harness.queries.withLock { $0 } == 1)
    }

    @Test func aCalendarReplyCannotCrossIntoTheNextMicUse() async throws {
        let harness = Harness()
        let (queries, requests) = AsyncStream.makeStream(of: CheckedContinuation<Bool, Never>.self)
        var replies = queries.makeAsyncIterator()
        let detector = CallDetector(
            source: harness.list, ownPID: 1, headphones: { false },
            linkedEventInProgress: { await withCheckedContinuation { requests.yield($0) } },
            appName: { _ in "Call App" }, now: { harness.time.withLock { $0 } },
            wait: { _ in try? await Task.sleep(for: .seconds(86_400)) })
        let running = FakeProcessList.process("com.example.calls", pid: 90, input: true)
        harness.list.set([running])
        await detector.refresh()
        harness.at(5)
        let first = Task { await detector.refresh() }
        let firstReply = try #require(await replies.next())

        harness.list.set([])
        await detector.refresh()
        harness.at(6)
        harness.list.set([running])
        await detector.refresh()
        harness.at(11)
        let second = Task { await detector.refresh() }
        let secondReply = try #require(await replies.next())

        firstReply.resume(returning: true)
        await first.value
        #expect(await detector.activity.candidates.isEmpty)

        secondReply.resume(returning: false)
        await second.value
        #expect(await detector.activity.candidates.isEmpty)
    }

    @Test func unknownAppWithNoLinkedEvent() async {
        let harness = Harness(linked: false)
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("com.example.calls", pid: 90, input: true)])
        await detector.refresh()
        harness.at(5)
        await detector.refresh()
        harness.at(60)
        await detector.refresh()
        #expect(await detector.activity.candidates.isEmpty)
        #expect(harness.queries.withLock { $0 } == 1)
    }

    @Test func sharedWebKitGetsNeitherAnOfferNorCalendarClassification() async {
        let harness = Harness(linked: true)
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("com.apple.WebKit.GPU", pid: 60, input: true)])
        await detector.refresh()
        harness.at(5)
        await detector.refresh()
        #expect(await detector.activity.input.map(\.pid) == [60])
        #expect(await detector.activity.candidates.isEmpty)
        #expect(harness.queries.withLock { $0 } == 0)
    }

    @Test func verifiedSafariStillProducesAnOfferWithoutReadingCalendar() async {
        let harness = Harness(linked: true)
        let detector = harness.detector()
        harness.list.set([
            FakeProcessList.process("com.apple.Safari", pid: 61, input: true),
            FakeProcessList.process("com.apple.WebKit.GPU", pid: 60, input: true),
        ])
        await detector.refresh()
        harness.at(5)
        await detector.refresh()
        #expect(
            await detector.activity.candidates == [
                CallCandidate(pid: 61, appID: "com.apple.Safari", name: "Safari", byCalendar: false)
            ])
        #expect(harness.queries.withLock { $0 } == 0)
    }

    @Test(arguments: [
        ("us.zoom.xos", "Zoom"),
        ("com.google.Chrome.helper", "Google Chrome"),
        ("com.google.Chrome.canary", "Google Chrome Canary"),
        ("com.google.Chrome.canary.helper", "Google Chrome Canary"),
        ("com.apple.Safari", "Safari"),
        ("com.microsoft.teams2.helper", "Microsoft Teams"),
        ("Cisco-Systems.Spark", "Webex"),
        ("com.microsoft.edgemac.helper", "Microsoft Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("company.thebrowser.Browser.helper", "Arc"),
        ("com.hnc.Discord.helper", "Discord"),
        ("com.tinyspeck.slackmacgap.helper", "Slack"),
    ])
    func knownHelperBundleIDsMapToTheirApp(bundleID: String, name: String) {
        #expect(CallDetector.knownApp(for: bundleID)?.name == name)
    }

    @Test func appIDPrefixesDoNotIdentifyAnotherApp() {
        #expect(CallDetector.knownApp(for: "com.google.Chrome.unknown") == nil)
        #expect(CallDetector.knownApp(for: "us.zoom.xosx") == nil)
        #expect(CallDetector.knownApp(for: "com.apple.SafariTechnologyPreview") == nil)
        #expect(CallDetector.knownApp(for: "com.apple.WebKit.GPU") == nil)
        #expect(CallDetector.knownApp(for: nil) == nil)
    }

    @Test func noQueryWhileNoProcessRunsInput() async {
        let harness = Harness(linked: true)
        let detector = harness.detector()
        harness.list.set([FakeProcessList.process("com.apple.Music", pid: 50, output: true)])
        for second in stride(from: 0.0, through: 600, by: 30) {
            harness.at(second)
            await detector.refresh()
        }
        let activity = await detector.activity
        #expect(activity.input.isEmpty)
        #expect(activity.candidates.isEmpty)
        #expect(harness.queries.withLock { $0 } == 0)
        #expect(await detector.nextWake == nil)
    }

    @Test func listenerCallbacksRefreshAndPublish() async throws {
        let harness = Harness()
        let detector = harness.detector()
        await detector.start()
        harness.list.set([FakeProcessList.process("us.zoom.xos", pid: 70, input: true)])
        // The first update is the start's read (headphones); the callback's refresh publishes the process.
        for await update in detector.activities where !update.input.isEmpty {
            #expect(update.input.map(\.pid) == [70])
            break
        }
        await detector.stop()
    }
}
