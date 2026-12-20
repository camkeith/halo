import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo
@testable import HaloUI

/// The meeting page in the library window, in front (add-meeting-replay D4): what a click beside the words and Space on
/// a button do.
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

    private static func space(in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(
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

    /// With Keyboard navigation on, every AppKit button of the page and its player keeps its own Space.
    @Test func spaceOnAFocusedButtonDoesNotPlay() async throws {
        let method = try #require(
            class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isFullKeyboardAccessEnabled)))
        let isOn: @convention(block) (NSObject) -> Bool = { _ in true }
        let was = method_setImplementation(method, imp_implementationWithBlock(isOn))
        defer { method_setImplementation(method, was) }
        let (window, playback) = try await Self.window(60, at: 5)
        defer { window.close() }
        let buttons = Self.all(NSButton.self, in: window.contentView).filter {
            $0.accessibilityLabel() == "Volume" || $0.title == "Volume"
        }
        let button = try #require(buttons.first)
        #expect(window.makeFirstResponder(button))
        try Self.space(in: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(playback.isPlaying)
    }
}
