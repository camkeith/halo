import CoreAudio
import Testing

@testable import HaloPlatform

/// The tap's stall rule (add-meeting-capture D3): silence counts only while another process plays.
@Suite struct TapWatchdogTests {
    @Test func idleOutputNeverStalls() {
        var watchdog = TapWatchdog(now: 0)
        for second in stride(from: 1.0, through: 60, by: 1) {
            #expect(watchdog.check(at: second, othersPlaying: false) == .ok)
        }
    }

    @Test func cyclesKeepAPlayingTapHealthy() {
        var watchdog = TapWatchdog(now: 0)
        for tenth in 1...300 {
            let now = Double(tenth) / 10
            watchdog.cycle(at: now)
            #expect(watchdog.check(at: now, othersPlaying: true) == .ok)
        }
    }

    @Test func aStallWhilePlayingRebuildsOnce() {
        var watchdog = TapWatchdog(now: 0)
        #expect(watchdog.check(at: 2.9, othersPlaying: true) == .ok)
        #expect(watchdog.check(at: 3, othersPlaying: true) == .rebuild)
        // The rebuilt tap delivers again.
        watchdog.cycle(at: 3.5)
        #expect(watchdog.check(at: 4, othersPlaying: true) == .ok)
        #expect(watchdog.check(at: 6, othersPlaying: true) == .ok)
    }

    @Test func twoStallsWithinTenSecondsGiveUnavailable() {
        var watchdog = TapWatchdog(now: 0)
        #expect(watchdog.check(at: 3, othersPlaying: true) == .rebuild)
        #expect(watchdog.check(at: 5, othersPlaying: true) == .ok)
        #expect(watchdog.check(at: 6, othersPlaying: true) == .unavailable)
    }

    @Test func aStallLaterThanTenSecondsRebuildsAgain() {
        var watchdog = TapWatchdog(now: 0)
        #expect(watchdog.check(at: 3, othersPlaying: true) == .rebuild)
        watchdog.cycle(at: 4)
        watchdog.cycle(at: 12)
        #expect(watchdog.check(at: 15, othersPlaying: true) == .rebuild)
    }

    @Test func playingAfterIdleStartsTheStallClockFresh() {
        var watchdog = TapWatchdog(now: 0)
        #expect(watchdog.check(at: 30, othersPlaying: false) == .ok)
        #expect(watchdog.check(at: 31, othersPlaying: true) == .ok)
        #expect(watchdog.check(at: 33, othersPlaying: true) == .rebuild)
    }

    @Test func theProcessListIsReadOnlyWhenNoCycleCame() {
        var watchdog = TapWatchdog(now: 0)
        var reads = 0
        func playing() -> Bool {
            reads += 1
            return true
        }
        #expect(watchdog.check(at: 1, othersPlaying: playing()) == .ok)
        #expect(reads == 0)
        #expect(watchdog.check(at: 3, othersPlaying: playing()) == .rebuild)
        #expect(reads == 1)
    }
}

/// Tap descriptions are constructed without accessing audio hardware.
@Suite struct TapDescriptionTests {
    @Test func theDescriptionExcludesExactlyHaloAndIsPrivateAndUnmuted() {
        let description = SystemAudioTap.tapDescription(excluding: 42)
        #expect(description.processes == [42])
        #expect(description.isExclusive)
        #expect(description.isPrivate)
        #expect(description.muteBehavior == .unmuted)
        #expect(!description.isMono)
    }

    @Test func callTapIncludesOnlyTheCallAppAndItsHelpers() throws {
        let bundleIDs: [String?] = [
            "com.google.Chrome", "com.google.Chrome.helper.renderer", "com.google.Chrome.canary",
            "com.google.Chrome.canary.helper", "com.apple.WebKit.GPU", "com.apple.Music", nil,
        ]
        let processes = bundleIDs.enumerated().map { index, bundleID in
            AudioProcess(
                objectID: UInt32(index + 1), pid: Int32(index + 1), bundleID: bundleID,
                runsInput: true, runsOutput: true)
        }
        let chrome = SystemAudioTap.Scope.callApp(bundleID: "com.google.Chrome")
        let members = try #require(chrome.membership(in: processes))
        let scoped = try #require(SystemAudioTap.tapDescription(including: members))
        #expect(scoped.processes == [1, 2])
        #expect(!scoped.isExclusive)
        #expect(scoped.isPrivate)
        let safari = SystemAudioTap.Scope.callApp(bundleID: "com.apple.Safari")
        let safariMembers = try #require(safari.membership(in: processes))
        #expect(SystemAudioTap.tapDescription(including: safariMembers) == nil)
    }

    @Test func aScopedTapOnlyRebuildsForChangesToTheAuthorizedProcessSet() throws {
        let scope = SystemAudioTap.Scope.callApp(bundleID: "com.google.Chrome")
        let main = AudioProcess(
            objectID: 1, pid: 100, bundleID: "com.google.Chrome", runsInput: true, runsOutput: true)
        let original = AudioProcess(
            objectID: 2, pid: 200, bundleID: "com.google.Chrome.helper.renderer", runsInput: false, runsOutput: true)
        let music = AudioProcess(
            objectID: 3, pid: 300, bundleID: "com.apple.Music", runsInput: false, runsOutput: true)
        let initial = try #require(scope.membership(in: [main, original]))
        #expect(scope.changedMembership(since: initial, in: [music, original, main]) == nil)

        // Core Audio can reuse an object ID for a new process. The unchanged main process still delivers IO.
        var replacement = original
        replacement.pid = 201
        let updated = try #require(scope.changedMembership(since: initial, in: [main, replacement, music]))
        #expect(updated.contains(.init(replacement)))
        #expect(!updated.contains(.init(original)))
        #expect(SystemAudioTap.tapDescription(including: updated)?.processes == [1, 2])

        let empty = try #require(scope.changedMembership(since: updated, in: [music]))
        #expect(empty.isEmpty)
        #expect(SystemAudioTap.tapDescription(including: empty) == nil)
        #expect(scope.changedMembership(since: nil, in: [music]) == nil)
        replacement.objectID = 4
        let returned = try #require(scope.changedMembership(since: nil, in: [music, replacement]))
        #expect(SystemAudioTap.tapDescription(including: returned)?.processes == [4])
    }

    @Test func globalAudioDoesNotEvaluateProcessMembership() {
        var reads = 0
        func processes() -> [AudioProcess] {
            reads += 1
            return []
        }
        let update = SystemAudioTap.Scope.allApps.changedMembership(since: nil, in: processes())
        #expect(update == nil)
        #expect(reads == 0)
    }

    @Test func everyDescriptionHasItsOwnUUID() {
        #expect(SystemAudioTap.tapDescription(excluding: 1).uuid != SystemAudioTap.tapDescription(excluding: 1).uuid)
    }
}
