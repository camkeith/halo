import AppKit
import Foundation
import HaloUI
import Testing

@testable import Halo

/// Audit round 4 (run role). `RepeatClick` and the library toolbar's hold (`LibraryWindowModel.recordMeetingPressed`):
/// the edges at 100 ms and 300 ms, the window clause, keyboard and VoiceOver presses right after a click, an
/// unrelated state change, and Record Now and the toolbar reaching the hold through `makeActions()`
/// (add-notch-meetings D8).
@MainActor @Suite(.serialized) struct MeetingHoldAttackTests {
    @MainActor final class Uptime {
        var now: TimeInterval = 100
    }

    @MainActor final class Sent {
        var stops: [Bool] = []
    }

    private static func rig() -> (model: LibraryWindowModel, clock: Uptime, sent: Sent) {
        let clock = Uptime()
        let sent = Sent()
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults(), uptime: { clock.now })
        model.host.recordMeeting = { sent.stops.append($0) }
        return (model, clock, sent)
    }

    /// The library reloads with the live meeting in `phase`, or with none.
    private static func reload(_ model: LibraryWindowModel, _ phase: MeetingPhase?) {
        model.state.snapshot.meetings =
            phase.map {
                [
                    LibraryItem(
                        id: "meeting-live", title: "Meeting", createdAt: Date(), kind: .meeting, appName: "Zoom",
                        meetingPhase: $0)
                ]
            } ?? []
    }

    private static func mouse(
        _ type: NSEvent.EventType = .leftMouseUp, clickCount: Int, age: TimeInterval = 0, at: TimeInterval? = nil,
        window: NSWindow? = nil
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: [],
                timestamp: at ?? ProcessInfo.processInfo.systemUptime - age, windowNumber: window?.windowNumber ?? 0,
                context: nil, eventNumber: 0, clickCount: clickCount, pressure: 0))
    }

    /// Space on the focused toolbar button: a key event, which has no click count.
    private static func space(at: TimeInterval? = nil) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: at ?? ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
    }

    /// Makes a fresh left mouse-up the app's current event, as AppKit does while it handles a click.
    private static func makeCurrentMouseUp(clickCount: Int) {
        guard let event = try? mouse(clickCount: clickCount) else { return }
        NSApp.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
    }

    /// Makes an application-defined event current, so no earlier click times the next press.
    private static func clearCurrentClick() {
        guard
            let event = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 0, data1: 0,
                data2: 0)
        else { return }
        NSApp.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
    }

    private static func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    // MARK: RepeatClick

    /// Only a left mouse-down or mouse-up with more than one click, from the last 100 ms, counts; a key event (which
    /// has no click count to read) and a right click never do.
    @Test func repeatClickCountsOnlyAFreshLeftMultiClick() throws {
        let t: TimeInterval = 1000
        #expect(!RepeatClick.isRepeat(nil, now: t))
        #expect(try RepeatClick.isRepeat(Self.mouse(clickCount: 2, at: t), now: t))
        #expect(try RepeatClick.isRepeat(Self.mouse(.leftMouseDown, clickCount: 2, at: t), now: t))
        #expect(try RepeatClick.isRepeat(Self.mouse(clickCount: 3, at: t), now: t))
        #expect(try !RepeatClick.isRepeat(Self.mouse(clickCount: 1, at: t), now: t))
        #expect(try RepeatClick.isRepeat(Self.mouse(clickCount: 2, at: t), now: t + 0.099), "99 ms old")
        #expect(try !RepeatClick.isRepeat(Self.mouse(clickCount: 2, at: t), now: t + 0.101), "101 ms old")
        #expect(try !RepeatClick.isRepeat(Self.mouse(clickCount: 2, at: t), now: t + 30), "an old double-click")
        #expect(try !RepeatClick.isRepeat(Self.mouse(.rightMouseUp, clickCount: 2, at: t), now: t))
        #expect(try !RepeatClick.isRepeat(Self.space(at: t), now: t), "a key press is never a repeat click")
    }

    /// With a window named, a double-click in another window is not this control's repeat; an event with no window
    /// still counts.
    @Test func repeatClickCountsOnlyInTheNamedWindow() throws {
        let t: TimeInterval = 1000
        let bar = Self.window()
        let note = Self.window()
        defer {
            bar.close()
            note.close()
        }
        let inBar = try Self.mouse(clickCount: 2, at: t, window: bar)
        let inNote = try Self.mouse(clickCount: 2, at: t, window: note)
        try #require(inBar.window === bar && inNote.window === note)
        #expect(RepeatClick.isRepeat(inBar, in: bar, now: t))
        #expect(!RepeatClick.isRepeat(inNote, in: bar, now: t), "a double-click in a note is not the bar's")
        #expect(try RepeatClick.isRepeat(Self.mouse(clickCount: 2, at: t), in: bar, now: t))
        #expect(RepeatClick.isRepeat(inNote, now: t), "no window named: any window counts")
    }

    // MARK: The library toolbar's hold

    /// The hold after Record turns into Stop Recording ends at exactly 300 ms, as the dial's and the bar's do.
    @Test func theToolbarsHoldEndsAtExactlyThreeHundredMilliseconds() {
        let (model, clock, sent) = Self.rig()
        Self.reload(model, .recording)
        #expect(model.state.meetingOpen)
        clock.now = 100 + BodyClickGate.swapDelay - 0.001
        model.recordMeetingPressed(event: nil)
        #expect(sent.stops.isEmpty, "299 ms after the change")
        clock.now = 100 + BodyClickGate.swapDelay
        model.recordMeetingPressed(event: nil)
        #expect(sent.stops == [true], "at 300 ms the press acts as the button shows")
    }

    /// A state change that leaves the button as it was (a hint, a reload with the meeting still paused) arms no hold.
    @Test func aChangeThatLeavesTheButtonArmsNoHold() {
        let (model, clock, sent) = Self.rig()
        clock.now = 200
        model.state.recordMeetingHint = "Option-Command-R"
        model.recordMeetingPressed(event: nil)
        #expect(sent.stops == [false], "a hint change is not the button changing")

        Self.reload(model, .recording)
        clock.now += 1
        Self.reload(model, .paused)
        model.recordMeetingPressed(event: nil)
        #expect(sent.stops == [false, true], "recording to paused keeps Stop Recording")
    }

    /// Record Now and the toolbar's button reach the hold through the window's actions, with `NSApp.currentEvent`.
    @Test func recordNowAndTheToolbarGoThroughTheHold() {
        defer { Self.clearCurrentClick() }
        let (model, clock, sent) = Self.rig()
        let actions = model.makeActions()
        Self.makeCurrentMouseUp(clickCount: 1)
        Self.reload(model, .recording)
        clock.now += 0.15
        actions.recordMeeting()
        #expect(sent.stops.isEmpty, "150 ms after Record turned into Stop Recording")
        Self.makeCurrentMouseUp(clickCount: 2)
        clock.now += 0.2
        actions.recordMeeting()
        #expect(sent.stops.isEmpty, "a fresh second click of a double-click")
        Self.makeCurrentMouseUp(clickCount: 1)
        clock.now += 0.2
        actions.recordMeeting()
        #expect(sent.stops == [true])
    }

    /// The spec's scenario: a double-click on Stop Recording stops the meeting and starts no new one, whether the
    /// second click lands before the library reloads, just after, or late because the main thread was busy.
    @Test func aDoubleClickOnStopRecordingStopsOnce() throws {
        let (model, clock, sent) = Self.rig()
        Self.reload(model, .recording)
        clock.now += 1
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 1))
        #expect(sent.stops == [true])
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 2))
        #expect(sent.stops == [true], "the second click before the reload")
        Self.reload(model, .writing)
        #expect(!model.state.meetingOpen)
        clock.now += 0.05
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 2, age: 0.02))
        #expect(sent.stops == [true], "the second click just after the reload")
        clock.now += 0.1
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 2, age: 0.25))
        #expect(sent.stops == [true], "a late second click 150 ms after the change")
    }

    /// A click handled late, behind a busy main thread, is timed when it was made: one made 100 ms after Record turned
    /// into Stop Recording is held even when Halo gets to it at 400 ms. A click older than the double-click interval
    /// is not this press's own, so that press is timed now and acts.
    @Test(.enabled(if: NSEvent.doubleClickInterval > 0.35)) func aClickHandledLateIsTimedWhenItWasMade() throws {
        let (model, clock, sent) = Self.rig()
        Self.reload(model, .recording)
        let changedAt = clock.now
        clock.now = changedAt + 0.4
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 1, age: 0.3))
        #expect(sent.stops.isEmpty, "a click made 100 ms after the change")
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 1, age: 0.05))
        #expect(sent.stops == [true], "a click made 350 ms after the change acts")
        Self.reload(model, .writing)
        clock.now += 0.4
        let old = try Self.mouse(clickCount: 1, age: NSEvent.doubleClickInterval + 0.05)
        model.recordMeetingPressed(event: old)
        #expect(sent.stops == [true, false], "an old click left as the current event does not time this press")
        Self.reload(model, .recording)
        clock.now += 0.4
        let other = Self.window()
        defer { other.close() }
        let elsewhere = try Self.mouse(clickCount: 1, age: 0.3, window: other)
        try #require(elsewhere.window === other)
        model.recordMeetingPressed(event: elsewhere)
        #expect(sent.stops == [true, false], "the toolbar names no window: any Halo click times the press")
    }

    private static func near(_ value: TimeInterval, _ expected: TimeInterval) -> Bool { abs(value - expected) < 1e-9 }

    /// `RepeatClick.pressAge`: a left click from within the double-click interval, in the named window, gives its age;
    /// a key press, a right click, a click from the future, an old click or one in another window give 0.
    @Test func pressAgeTakesOnlyThisPressesClick() throws {
        let t: TimeInterval = 1000
        let bar = Self.window()
        let note = Self.window()
        defer {
            bar.close()
            note.close()
        }
        #expect(RepeatClick.pressAge(nil, now: t, interval: 0.5) == 0)
        #expect(try Self.near(RepeatClick.pressAge(Self.mouse(clickCount: 1, at: t - 0.2), now: t, interval: 0.5), 0.2))
        #expect(
            try Self.near(
                RepeatClick.pressAge(Self.mouse(.leftMouseDown, clickCount: 2, at: t - 0.2), now: t, interval: 0.5), 0.2
            ))
        #expect(try RepeatClick.pressAge(Self.mouse(clickCount: 1, at: t - 0.5), now: t, interval: 0.5) == 0)
        #expect(try RepeatClick.pressAge(Self.mouse(clickCount: 1, at: t + 0.1), now: t, interval: 0.5) == 0)
        #expect(try RepeatClick.pressAge(Self.mouse(.rightMouseUp, clickCount: 1, at: t - 0.2), now: t) == 0)
        #expect(try RepeatClick.pressAge(Self.space(at: t - 0.2), now: t) == 0)
        let inBar = try Self.mouse(clickCount: 1, at: t - 0.2, window: bar)
        let inNote = try Self.mouse(clickCount: 1, at: t - 0.2, window: note)
        #expect(Self.near(RepeatClick.pressAge(inBar, in: bar, now: t, interval: 0.5), 0.2))
        #expect(RepeatClick.pressAge(inNote, in: bar, now: t, interval: 0.5) == 0)
    }

    /// A double-click AppKit handled more than 100 ms ago is not this press; one from 50 ms ago is.
    @Test func theFreshnessEdgeOnTheToolbar() throws {
        let (model, _, sent) = Self.rig()
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 2, age: 0.05))
        #expect(sent.stops.isEmpty, "a second click from 50 ms ago")
        model.recordMeetingPressed(event: try Self.mouse(clickCount: 2, age: 0.15))
        #expect(sent.stops == [false], "a double-click left as the current event 150 ms ago")
    }

    /// Space on the focused button, right after a double-click elsewhere, acts and never reads a click count.
    @Test func aKeyboardPressActs() throws {
        let (model, _, sent) = Self.rig()
        model.recordMeetingPressed(event: try Self.space())
        #expect(sent.stops == [false])
    }
}
