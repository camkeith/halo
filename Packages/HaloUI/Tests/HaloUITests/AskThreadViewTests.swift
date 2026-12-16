import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct AskThreadViewTests {
    private static let quiet = AskAppearance(reduceMotion: true)

    @MainActor private final class Fixture {
        let thread = AskThreadView(frame: .init(x: 0, y: 0, width: 840, height: 260))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 840, height: 260), styleMask: [.borderless],
            backing: .buffered, defer: true)
        init() {
            window.isReleasedWhenClosed = false
            window.contentView = thread
            window.contentView?.layoutSubtreeIfNeeded()
        }
        deinit { MainActor.assumeIsolated { window.close() } }
    }

    private func rows(
        _ total: Int = 10, version: String = "v", turn: Int = -1, lastHeight: CGFloat = 110,
        finished: Bool = false, completedBlocks: Int = 0
    ) -> [AskThreadRow] {
        (0..<total).flatMap { n in
            let id = n == turn ? version : "v\(n)"
            return [
                AskThreadRow(turn: "t\(n)", version: id, side: .owner, label: "You, question \(n)") {
                    Text("Question").frame(maxWidth: .infinity, alignment: .trailing).frame(height: 48)
                },
                AskThreadRow(
                    turn: "t\(n)", version: id, side: .reply, label: "Halo, answer \(n)", finished: finished,
                    completedBlockCount: completedBlocks
                ) {
                    Text("Answer").frame(height: n == total - 1 ? lastHeight : 110)
                },
            ]
        }
    }

    private func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    @Test func pinnedStreamingInsetAndOwnerScroll() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        thread.update(rows: rows(), appearance: Self.quiet)
        #expect(thread.endDistance < 1)
        let before = thread.contentView.bounds.minY
        thread.update(rows: rows(lastHeight: 220), appearance: Self.quiet)
        #expect(abs(thread.contentView.bounds.minY - before - 110) < 1)
        thread.setComposerInset(120, field: nil)
        #expect(thread.contentInsets.bottom == 120)
        #expect(thread.endDistance < 1)
        // A programmatic offset followed by a re-render cannot take the pin.
        thread.contentView.scroll(to: .zero)
        thread.update(rows: rows(lastHeight: 240), appearance: Self.quiet)
        #expect(thread.pinned && thread.endDistance < 1)
        thread.keyDown(with: key(116))
        #expect(!thread.pinned && thread.showsJump)
        let readingOffset = thread.contentView.bounds.minY
        thread.update(rows: rows(lastHeight: 300), appearance: Self.quiet)
        #expect(abs(thread.contentView.bounds.minY - readingOffset) < 1)
        #expect(thread.performKeyEquivalent(with: key(125, flags: .command)))
        #expect(thread.pinned && !thread.showsJump && thread.endDistance < 1)
    }

    @Test func keepsTurnPositionAndInsertsAtFinalFrame() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        var firstFrames: [ObjectIdentifier: CGRect] = [:]
        thread.onInsert = { view in firstFrames[ObjectIdentifier(view)] = view.frame }
        let path = rows()
        thread.update(rows: path, appearance: .init())
        let owner = try #require(thread.rowView(path[0].id))
        #expect(firstFrames[ObjectIdentifier(owner)] == owner.frame)
        #expect(abs(owner.frame.width - 680) <= 1)
        #expect(abs(owner.frame.midX - thread.contentView.bounds.midX) <= 1)
        thread.keyDown(with: key(116))
        let original = try #require(thread.rowView(path[14].id))
        let screenY = original.frame.minY - thread.contentView.bounds.minY
        var changed = rows(version: "fork", turn: 7)
        // A reflow above the switched turn requires a real scroll correction, even if the host stays the same size.
        changed[1] = AskThreadRow(turn: "t0", version: "v0", side: .reply, label: "Halo, expanded work") {
            Text("Expanded").frame(height: 240)
        }
        thread.update(rows: changed, appearance: Self.quiet)
        let replacement = try #require(thread.rowView(changed[14].id))
        #expect(thread.rowView(path[0].id) === owner)
        #expect(thread.rowView(path[14].id) == nil)
        #expect(abs(replacement.frame.minY - thread.contentView.bounds.minY - screenY) < 1)
        #expect(firstFrames[ObjectIdentifier(replacement)] == replacement.frame)
    }

    @Test func versionSwitchWhilePinnedDoesNotCancelFollowing() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let prior = rows(3)
        thread.update(rows: prior, appearance: Self.quiet)
        let old = try #require(thread.rowView(prior[4].id))
        let offset = old.frame.minY - thread.contentView.bounds.minY
        let fork = rows(3, version: "fork", turn: 2, lastHeight: 380)
        thread.update(rows: fork, appearance: Self.quiet)
        let selected = try #require(thread.rowView(fork[4].id))
        #expect(abs(selected.frame.minY - thread.contentView.bounds.minY - offset) <= 1)
        #expect(thread.pinned)
        thread.update(rows: rows(3, version: "fork", turn: 2, lastHeight: 410), appearance: Self.quiet)
        #expect(thread.pinned && thread.endDistance <= 1)
        thread.update(rows: rows(3, version: "short", turn: 2, lastHeight: 35), appearance: Self.quiet)
        #expect(thread.endDistance <= 1)
    }

    private struct BubbleProbe: NSViewRepresentable {
        final class Marker: NSView {}
        func makeNSView(context: Context) -> Marker { Marker() }
        func updateNSView(_ nsView: Marker, context: Context) {}
    }

    @Test func firstBubbleIsRightAlignedFromInsertionThroughOverflow() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let first = AskThreadRow(turn: "first", version: "first", side: .owner, label: "You, First") {
            AskBubbleLayout { BubbleProbe().frame(width: 90, height: 30) }
        }
        var initialX: CGFloat?
        thread.onInsert = { host in
            host.layoutSubtreeIfNeeded()
            if let marker = askDescendants(host, BubbleProbe.Marker.self).first {
                initialX = marker.convert(marker.bounds, to: thread.documentView).maxX
            }
        }
        thread.update(rows: [first], appearance: .init())
        let painted = try #require(initialX)
        #expect(abs(painted - (thread.contentView.bounds.midX + 340)) < 1)
        thread.update(rows: [first] + rows(), appearance: .init())
        let host = try #require(thread.rowView(first.id))
        host.layoutSubtreeIfNeeded()
        let marker = try #require(askDescendants(host, BubbleProbe.Marker.self).first)
        #expect(abs(marker.convert(marker.bounds, to: thread.documentView).maxX - painted) < 1)
    }

    @Test func ownerScrollThresholdsAndFinalBlockReveal() async throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let initial = rows()
        thread.update(rows: initial, appearance: Self.quiet)
        let end = thread.contentView.bounds.minY
        for (gap, pinned, jump) in [(24.0, true, false), (25, false, false), (48, false, false), (49, false, true)] {
            thread.contentView.scroll(to: .init(x: 0, y: end - gap))
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: thread)
            #expect(thread.pinned == pinned)
            #expect(thread.showsJump == jump)
        }
        thread.jumpToLatest()
        let row = try #require(thread.rowView(initial.last!.id))
        thread.update(rows: rows(lastHeight: 250, finished: true), appearance: .init())
        #expect(row.frame.height < 250)
        // Offscreen windows have no display link. Supply the display layout after the easing interval.
        try await Task.sleep(for: .milliseconds(220))
        thread.needsLayout = true
        thread.layoutSubtreeIfNeeded()
        #expect(abs(row.frame.height - 250) < 1)
        #expect(thread.pinned && thread.endDistance < 1)
        thread.update(rows: initial, appearance: Self.quiet)
        thread.update(rows: rows(lastHeight: 250, finished: true), appearance: Self.quiet)
        #expect(abs(row.frame.height - 250) < 1)
    }

    @Test func completedBlocksEaseWhileTokensInTheOpenBlockLayoutImmediately() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let initial = rows(1)
        thread.update(rows: initial, appearance: .init())
        let reply = try #require(thread.rowView(initial[1].id))
        thread.update(rows: rows(1, lastHeight: 140), appearance: .init())
        #expect(reply.frame.height == 140)
        thread.update(rows: rows(1, lastHeight: 210, completedBlocks: 1), appearance: .init())
        #expect(reply.frame.height >= 140 && reply.frame.height < 210)
        thread.update(rows: rows(1, lastHeight: 210, completedBlocks: 1), appearance: Self.quiet)
        #expect(reply.frame.height == 210)
        thread.update(rows: rows(1, lastHeight: 290, completedBlocks: 2), appearance: .init())
        #expect(reply.frame.height >= 210 && reply.frame.height < 290)
    }

    @Test func remountAfterFieldDeallocationReinstallsReadLatestAnswer() async throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let handle = AskComposerFieldHandle()
        thread.update(rows: rows(1), appearance: Self.quiet)
        weak var old: AskComposerTextView?
        autoreleasepool {
            // This lifecycle test needs only an NSTextView's accessibility element, not the live text-layout graph.
            let field = AskComposerTextView(frame: .zero, textContainer: nil)
            old = field
            handle.textView = field
            thread.setComposerInset(60, field: handle)
            #expect(field.accessibilityCustomActions()?.contains { $0.name == "Read Latest Answer" } == true)
        }
        // TextKit schedules layout work on the next main-loop pass.
        for _ in 0..<20 where old != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(old == nil)
        let replacement = AskComposerTextView()
        handle.textView = replacement
        thread.setComposerInset(60, field: handle)
        #expect(replacement.accessibilityCustomActions()?.last?.handler?() == true)
    }

    @Test func citationRotorReachesAnActivatableSpan() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let source = AskSourceInput(
            id: 1, sourceID: "price", title: "Pricing review", symbol: "doc", time: "Fri 12:04 PM")
        let input = AskReplyInput(
            versionID: "v", completed: [.paragraph([.text("Friday"), .anchor(1)])], open: nil,
            sources: [source], result: .searchOnly, workLine: "Worked for 1 s", evidence: [],
            time: "", timeTooltip: "", spokenText: "Friday", spokenValue: "",
            last: true, readAloudAvailable: false)
        var opened: [Int] = []
        let row = AskThreadRow(turn: "t", version: "v", side: .reply, label: "Halo, Friday") {
            AskReplyView(
                reply: input, appearance: Self.quiet, recover: { _ in }, perform: { _ in },
                selectVersion: { _ in }, citation: { n, _ in opened.append(n) })
        }
        thread.update(rows: [row], appearance: Self.quiet)
        thread.layoutSubtreeIfNeeded()
        let rotor = try #require(thread.accessibilityCustomRotors().first { $0.label == "Citations" })
        let search = NSAccessibilityCustomRotor.SearchParameters()
        search.searchDirection = .next
        search.filterString = "pricing"
        let result = try #require(thread.rotor(rotor, resultFor: search))
        #expect(result.customLabel == source.label)
        let target = try #require(result.targetElement as? AskSourceButton)
        #expect(target.previewsOnHover)
        #expect(target.accessibilityPerformPress())
        #expect(opened == [1])
        target.isEnabled = false
        #expect(!target.accessibilityPerformPress())
        target.isEnabled = true
        search.currentItem = result
        #expect(thread.rotor(rotor, resultFor: search) == nil)
        thread.update(rows: [], appearance: Self.quiet)
        #expect(!target.accessibilityPerformPress())
        #expect(opened == [1])
    }

    @Test func resizeKeepsVisibleTurnAndLateComposerFieldReceivesAction() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let handle = AskComposerFieldHandle()
        thread.setComposerInset(100, field: handle)
        let text = String(repeating: "Words that wrap. ", count: 45)
        let path = (0..<12).flatMap { n in
            [
                AskThreadRow(turn: "t\(n)", version: "v\(n)", side: .owner, label: "You, question") {
                    Text("Question")
                },
                AskThreadRow(turn: "t\(n)", version: "v\(n)", side: .reply, label: "Halo, answer") {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                },
            ]
        }
        thread.update(rows: path, appearance: Self.quiet)
        thread.keyDown(with: key(116))
        let top = thread.contentView.bounds.minY
        let visibleID = try #require(path.first(where: { (thread.rowView($0.id)?.frame.maxY ?? 0) > top })?.id)
        let visible = try #require(thread.rowView(visibleID))
        let offset = visible.frame.minY - top
        let field = AskComposerTextView()
        handle.textView = field
        fixture.window.setContentSize(.init(width: 440, height: 260))
        thread.layoutSubtreeIfNeeded()
        #expect(!thread.pinned)
        #expect(abs(visible.frame.minY - thread.contentView.bounds.minY - offset) <= 1)
        #expect(field.accessibilityCustomActions()?.contains { $0.name == "Read Latest Answer" } == true)
    }

    @Test func rotorsAndFieldActionFollowCurrentRows() throws {
        let fixture = Fixture()
        let thread = fixture.thread
        let field = AskComposerTextView()
        let handle = AskComposerFieldHandle()
        handle.textView = field
        thread.setComposerInset(60, field: handle)
        thread.update(rows: rows(2), appearance: Self.quiet)
        let rotors = thread.accessibilityCustomRotors()
        let turns = try #require(rotors.first { $0.label == "Turns" })
        #expect(rotors.contains { $0.label == "Citations" })
        let search = NSAccessibilityCustomRotor.SearchParameters()
        search.searchDirection = .next
        let first = try #require(thread.rotor(turns, resultFor: search))
        #expect(first.customLabel == "You, question 0")
        search.currentItem = first
        #expect(thread.rotor(turns, resultFor: search)?.customLabel == "Halo, answer 0")
        let actions = field.accessibilityCustomActions() ?? []
        #expect(actions.map(\.name).contains("Read Latest Answer"))
        #expect(actions.last?.handler?() == true)
        thread.update(rows: [], appearance: Self.quiet)
        #expect(field.accessibilityCustomActions()?.contains { $0.name == "Read Latest Answer" } != true)
    }
}
