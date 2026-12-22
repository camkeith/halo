import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo
@testable import HaloUI

/// The meeting page in the library window, in front (add-meeting-replay D4): what a click beside the words does and
/// where Space goes.
@MainActor @Suite(.serialized) struct MeetingReplayWindowTests {
    private static func window(_ count: Int, at position: Double? = nil) async throws -> (
        NSWindow, MeetingPlaybackController
    ) {
        let input = MeetingViewInput(
            id: "m", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_652_120),
            durationMilliseconds: count * 2_000, language: .init(id: "en", name: "English"), phase: .done,
            segments: (0..<count).map { index in
                MeetingSegmentInput(
                    id: "s\(index)", speaker: index.isMultiple(of: 2) ? .me : .others,
                    startMilliseconds: index * 2_000, endMilliseconds: index * 2_000 + 1_800,
                    text: "Segment \(index) with a few more words to wrap", isFinal: true)
            })
        let playback = MeetingPlaybackController.fixture(input, at: position)
        var state = LibraryFixtures.shipped(.section(.meetings))
        state.path = [.item(.meeting, input.id)]
        let window = LibraryFixtures.window(
            state,
            ownerView: LibraryOwnerViews.fixed(
                DictationsFixtures.state(.list), meeting: .make(input), playback: playback))
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        try #require(NSApp.keyWindow === window)
        return (window, playback)
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// From the app down, as a pressed key comes.
    private static func space() throws {
        let window = try #require(NSApp.keyWindow)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.sendEvent(
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        }
    }

    /// The empty space under a short transcript, and the margin of a long one.
    @Test(arguments: [2, 200]) func aClickBesideTheWordsEndsAnEditOfTheTitle(_ lines: Int) async throws {
        let (window, _) = try await Self.window(lines)
        defer { window.close() }
        let title = try #require(
            Self.all(NSTextField.self, in: window.contentView).first { $0.stringValue == "Weekly sync" })
        #expect(window.makeFirstResponder(title))
        try #require(title.currentEditor() != nil)
        let scroll = try #require(title.enclosingScrollView)
        let point = scroll.convert(
            NSPoint(x: scroll.bounds.maxX - 24, y: scroll.bounds.maxY - scroll.contentInsets.bottom - 24), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        #expect(await eventually { title.currentEditor() == nil })
    }

    /// Space goes to the focused control, and nothing in the window also plays or pauses. A view stands in for Volume and
    /// the other buttons: they are SwiftUI's, which take the focus only with the Mac's own Keyboard navigation setting
    /// (task 1.12).
    @Test func spaceOnAFocusedControlDoesNotPlay() async throws {
        final class Control: NSView {
            var keys = ""
            override var acceptsFirstResponder: Bool { true }
            override func keyDown(with event: NSEvent) { keys += event.characters ?? "" }
        }
        let (window, playback) = try await Self.window(60, at: 5)
        defer { window.close() }
        try #require(playback.isPlaying)
        let control = Control(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        try #require(window.contentView).addSubview(control)
        #expect(window.makeFirstResponder(control))
        try Self.space()
        #expect(await eventually { control.keys == " " })
        try await Task.sleep(for: .milliseconds(200))
        #expect(playback.isPlaying)
    }
}
