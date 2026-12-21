import Foundation
import Testing

@testable import HaloPlatform

/// Quit and Reopen terminates from a run loop callout, never inside the task that launched the new instance (round 4).
@MainActor
struct RelaunchTests {
    /// The launch's task hands `terminate` to the run loop and returns; nothing terminates inside it.
    @Test func terminateGoesThroughTheRunLoop() async {
        var scheduled: [@MainActor () -> Void] = []
        var terminated = 0
        Relaunch.quitAndReopen(
            open: {}, terminate: { terminated += 1 }, perform: { scheduled.append($0) })
        for _ in 0..<100 where scheduled.isEmpty { await Task.yield() }
        #expect(scheduled.count == 1)
        #expect(terminated == 0, "terminated inside the task")
        scheduled.first?()
        #expect(terminated == 1)
    }

    /// A failed launch keeps this instance: nothing is scheduled.
    @Test func aFailedLaunchStaysRunning() async {
        struct LaunchFailed: Error {}
        var scheduled = 0
        Relaunch.quitAndReopen(
            open: { throw LaunchFailed() }, terminate: { Issue.record("terminated") }, perform: { _ in scheduled += 1 })
        for _ in 0..<100 { await Task.yield() }
        #expect(scheduled == 0)
    }

    /// The default callout runs on the main run loop's default mode.
    @Test func theCalloutRunsOnTheMainRunLoop() {
        var ran = false
        Relaunch.onRunLoop { ran = true }
        #expect(!ran)
        let deadline = Date().addingTimeInterval(5)
        while !ran, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        #expect(ran)
    }

    /// Only in the default mode: not in the modal panel mode AppKit's quit loop runs in after `.terminateLater`, which
    /// AppKit makes a common mode (round 5, mutant RL6).
    @Test func theCalloutWaitsOutTheModalPanelMode() {
        let modal = RunLoop.Mode("NSModalPanelRunLoopMode")
        // As AppKit does, so a callout in the common modes would run in it. A timer keeps the mode from being empty,
        // which would make each run below return at once.
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(rawValue: modal.rawValue as CFString))
        let keepAlive = Timer(timeInterval: 600, repeats: false) { _ in }
        RunLoop.main.add(keepAlive, forMode: modal)
        defer { keepAlive.invalidate() }
        var ran = false
        Relaunch.onRunLoop { ran = true }
        for _ in 0..<5 { RunLoop.main.run(mode: modal, before: Date().addingTimeInterval(0.02)) }
        #expect(!ran, "ran in the modal panel mode")
        let deadline = Date().addingTimeInterval(5)
        while !ran, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        #expect(ran)
    }
}
