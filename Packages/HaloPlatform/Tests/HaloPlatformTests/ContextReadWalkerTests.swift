import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// A clock that moves only when a fake node is messaged: each AX call costs `cost`.
final class StepClock: AXReaderClock {
    private let state: Mutex<ContinuousClock.Instant>
    let cost: Duration

    init(cost: Duration = .zero) {
        self.cost = cost
        state = Mutex(ContinuousClock.now)
    }

    func now() -> ContinuousClock.Instant { state.withLock { $0 } }
    func sleep(until deadline: ContinuousClock.Instant) async {}
    func advance() { state.withLock { $0 += cost } }
}

/// One fake element: its text is read only by range or, for static texts, by value; every message is counted.
final class FakeNode: ContextNode {
    let roleName: String?
    let titleText: String?
    let valueText: String?
    let kids: [FakeNode]
    let selection: Range<Int>?
    let clock: StepClock
    private let log = Mutex(Log())

    struct Log {
        var timeouts: [(seconds: Double, at: ContinuousClock.Instant)] = []
        var calls: [String] = []
        var ranges: [Range<Int>] = []
    }

    init(
        clock: StepClock, role: String? = "AXGroup", title: String? = nil, value: String? = nil,
        children: [FakeNode] = [], selection: Range<Int>? = nil
    ) {
        self.clock = clock
        roleName = role
        titleText = title
        valueText = value
        kids = children
        self.selection = selection
    }

    var calls: [String] { log.withLock { $0.calls } }
    var timeouts: [(seconds: Double, at: ContinuousClock.Instant)] { log.withLock { $0.timeouts } }
    var ranges: [Range<Int>] { log.withLock { $0.ranges } }

    private func message<Value>(_ name: String, _ value: Value) -> Value {
        log.withLock { $0.calls.append(name) }
        clock.advance()
        return value
    }

    func setTimeout(_ seconds: Double) { log.withLock { $0.timeouts.append((seconds, clock.now())) } }
    func role() -> String? { message("role", roleName) }
    func title() -> String? { message("title", titleText) }
    func value() -> String? { message("value", valueText) }
    func children() -> [FakeNode] { message("children", kids) }
    func selectedRange() -> Range<Int>? { message("selectedRange", selection) }
    func characterCount() -> Int? { message("characterCount", valueText.map { $0.utf16.count }) }

    func units(in range: Range<Int>) -> [UInt16]? {
        log.withLock { $0.ranges.append(range) }
        guard let valueText else { return message("units", nil) }
        let units = Array(valueText.utf16)
        guard range.lowerBound >= 0, range.upperBound <= units.count else { return message("units", nil) }
        return message("units", Array(units[range]))
    }
}

@Suite struct ContextReadWalkerTests {
    private static let budgetSeconds = 0.060

    /// A window with `count` titled leaves under one group.
    private static func window(_ clock: StepClock, leaves count: Int) -> FakeNode {
        let leaves = (0..<count).map { FakeNode(clock: clock, role: "AXStaticText", value: "Line \($0)") }
        return FakeNode(
            clock: clock, role: "AXWindow", title: "Re: plan",
            children: [FakeNode(clock: clock, children: leaves)])
    }

    @Test func theThreadWalkStopsAt200Elements() {
        let clock = StepClock()
        let window = Self.window(clock, leaves: 500)
        let target = FakeNode(clock: clock, role: "AXTextArea", value: "", selection: 0..<0)
        let read = ContextReadWalker.read(
            target: target, window: window, options: ContextReadOptions(thread: true), clock: clock)
        let visited = [window, window.kids[0]] + window.kids[0].kids
        #expect(visited.filter { $0.calls.contains("role") }.count == 200)
        #expect(read.thread.first == "Re: plan")
        #expect(read.thread.count == 199)
    }

    @Test func theBudgetEndsTheReadAndKeepsWhatWasRead() {
        let clock = StepClock(cost: .milliseconds(20))
        let text = String(repeating: "word ", count: 2_000)
        let target = FakeNode(clock: clock, role: "AXTextArea", value: text, selection: 5_000..<5_000)
        let window = Self.window(clock, leaves: 10)
        let start = clock.now()
        let read = ContextReadWalker.read(
            target: target, window: window,
            options: ContextReadOptions(around: true, screenNames: true, thread: true, learn: true), clock: clock)
        // selectedRange, characterCount and the around range take the whole 60 ms.
        #expect(read.around?.utf16.count == 2_000)
        #expect(read.fieldRegion == nil)
        #expect(read.windowTitle == nil)
        #expect(read.thread.isEmpty)
        #expect(clock.now() - start == .milliseconds(60))
        #expect(window.calls.isEmpty)
    }

    @Test func eachTimeoutIsTheRemainingBudgetAndAtLeast10Milliseconds() {
        let clock = StepClock(cost: .milliseconds(7))
        let text = String(repeating: "abc ", count: 100)
        let target = FakeNode(clock: clock, role: "AXTextArea", value: text, selection: 200..<200)
        let window = Self.window(clock, leaves: 50)
        let start = clock.now()
        let deadline = start + .milliseconds(60)
        _ = ContextReadWalker.read(
            target: target, window: window,
            options: ContextReadOptions(around: true, screenNames: true, thread: true, learn: true), clock: clock)
        let all = [target, window, window.kids[0]] + window.kids[0].kids
        let set = all.flatMap { node in node.timeouts.filter { $0.seconds > 0 } }
        #expect(!set.isEmpty)
        for timeout in set {
            let remaining = deadline - timeout.at
            let parts = remaining.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            #expect(timeout.seconds >= 0.010 - 1e-9)
            #expect(timeout.seconds <= max(seconds, 0.010) + 1e-9)
        }
        // Every messaged node got a timeout before its first call.
        for node in all where !node.calls.isEmpty { #expect(!node.timeouts.isEmpty) }
        // The target and the window go back to the global timeout.
        #expect(target.timeouts.last?.seconds == 0)
        #expect(window.timeouts.last?.seconds == 0)
    }

    @Test func anOptionThatIsOffReadsNothingForItsField() {
        let clock = StepClock()
        let target = FakeNode(clock: clock, role: "AXTextArea", value: "hello there", selection: 5..<5)
        let window = Self.window(clock, leaves: 3)

        let titleOnly = ContextReadWalker.read(
            target: target, window: window, options: ContextReadOptions(screenNames: true), clock: clock)
        #expect(titleOnly == ContextRead(windowTitle: "Re: plan"))
        #expect(target.calls.isEmpty)
        #expect(window.calls == ["title"])

        let aroundOnly = ContextReadWalker.read(
            target: target, window: window, options: ContextReadOptions(around: true), clock: clock)
        #expect(aroundOnly.around == "hello there")
        #expect(aroundOnly.aroundCaret == 5)
        #expect(aroundOnly.caret == nil)
        #expect(aroundOnly.fieldRegion == nil)
        #expect(aroundOnly.windowTitle == nil)
        #expect(aroundOnly.thread.isEmpty)
        #expect(window.calls == ["title"])

        let none = ContextReadWalker.read(target: target, window: window, options: ContextReadOptions(), clock: clock)
        #expect(none == .empty)
    }

    @Test func theFieldRegionIsReadByRangeAndTheWholeValueNever() {
        let clock = StepClock()
        let text = String(repeating: "0123456789", count: 1_000)
        let target = FakeNode(clock: clock, role: "AXTextArea", value: text, selection: 5_000..<5_000)
        let read = ContextReadWalker.read(
            target: target, window: nil, options: ContextReadOptions(caret: true, around: true, learn: true),
            clock: clock)
        let units = Array(text.utf16)
        #expect(read.fieldRegion == String(decoding: units[1_000..<9_000], as: UTF16.self))
        #expect(read.around == String(decoding: units[3_500..<5_500], as: UTF16.self))
        #expect(read.caret == ContextCaret(before: "4567890123456789", after: "01234567"))
        #expect(!target.calls.contains("value"))
        #expect(target.ranges == [4_984..<5_008, 3_500..<5_500, 1_000..<9_000])
    }

    @Test func rangesNearTheEdgesAreClamped() {
        let clock = StepClock()
        let target = FakeNode(clock: clock, role: "AXTextField", value: "short", selection: 2..<2)
        let read = ContextReadWalker.read(
            target: target, window: nil, options: ContextReadOptions(caret: true), clock: clock)
        #expect(read.caret == ContextCaret(before: "sh", after: "ort"))
        #expect(target.ranges == [0..<5])
    }

    @Test func aSelectionGivesNoCaretButStillTheAround() {
        let clock = StepClock()
        let target = FakeNode(clock: clock, role: "AXTextArea", value: "hello there", selection: 2..<5)
        let read = ContextReadWalker.read(
            target: target, window: nil, options: ContextReadOptions(caret: true, around: true), clock: clock)
        #expect(read.caret == nil)
        #expect(read.around == "hello there")
    }

    /// The limits count from the selection's start, so selecting a whole document reads no more than a caret there
    /// (issue #196).
    @Test func aLongSelectionIsReadToTheSameLimits() {
        let clock = StepClock()
        let text = String(repeating: "0123456789", count: 10_000)
        let options = ContextReadOptions(caret: true, around: true, learn: true)
        let whole = FakeNode(clock: clock, role: "AXTextArea", value: text, selection: 0..<100_000)
        let read = ContextReadWalker.read(target: whole, window: nil, options: options, clock: clock)
        #expect(whole.ranges == [0..<500, 0..<4_000])
        #expect(read.around?.utf16.count == 500)
        #expect(read.aroundCaret == 0)
        #expect(read.fieldRegion?.utf16.count == 4_000)
        let part = FakeNode(clock: clock, role: "AXTextArea", value: text, selection: 10_000..<90_000)
        let middle = ContextReadWalker.read(target: part, window: nil, options: options, clock: clock)
        #expect(part.ranges == [8_500..<10_500, 6_000..<14_000])
        #expect(middle.aroundCaret == 1_500)
    }

    @Test func aSelectionOutsideTheFieldReadsNoText() {
        // NSNotFound, a range ending past the field, and Int.max: none may trap or read text.
        for selection in [Int.max..<Int.max, 3..<40, (Int.max - 1)..<Int.max] {
            let clock = StepClock()
            let target = FakeNode(clock: clock, role: "AXTextArea", value: "hello there", selection: selection)
            let read = ContextReadWalker.read(
                target: target, window: nil, options: ContextReadOptions(caret: true, around: true, learn: true),
                clock: clock)
            #expect(read == .empty)
            #expect(target.ranges.isEmpty)
        }
    }

    @Test func anUnknownFieldLengthReadsNoText() {
        let clock = StepClock()
        let target = FakeNode(clock: clock, role: "AXTextArea", value: nil, selection: 0..<0)
        let read = ContextReadWalker.read(
            target: target, window: nil, options: ContextReadOptions(caret: true, around: true), clock: clock)
        #expect(read == .empty)
        #expect(target.ranges.isEmpty)
    }

    @Test func aCaretAtEitherEndOfTheFieldIsRead() {
        let clock = StepClock()
        let start = FakeNode(clock: clock, role: "AXTextField", value: "hello there", selection: 0..<0)
        #expect(
            ContextReadWalker.read(target: start, window: nil, options: ContextReadOptions(caret: true), clock: clock)
                .caret == ContextCaret(before: "", after: "hello th"))
        let end = FakeNode(clock: clock, role: "AXTextField", value: "hello there", selection: 11..<11)
        #expect(
            ContextReadWalker.read(target: end, window: nil, options: ContextReadOptions(caret: true), clock: clock)
                .caret == ContextCaret(before: "hello there", after: ""))
    }

    @Test func rangeMathNeverSplitsASurrogatePair() {
        let clock = StepClock()
        // "😀" is two UTF-16 units; 16 units before the caret start inside the first, 8 after end inside the second.
        let text = "a😀" + String(repeating: "b", count: 15) + "c" + String(repeating: "d", count: 6) + "😀"
        let caret = Array(("a😀" + String(repeating: "b", count: 15)).utf16).count
        let target = FakeNode(clock: clock, role: "AXTextArea", value: text, selection: caret..<caret)
        let read = ContextReadWalker.read(
            target: target, window: nil, options: ContextReadOptions(caret: true), clock: clock)
        #expect(read.caret == ContextCaret(before: String(repeating: "b", count: 15), after: "cdddddd"))
        #expect(read.caret?.before.contains("\u{FFFD}") == false)
        #expect(read.caret?.after.contains("\u{FFFD}") == false)
    }

    @Test func wholeTrimsHalfPairsAndMovesTheCaret() {
        let pair = Array("😀".utf16)
        let units = [pair[1]] + Array("ab".utf16) + [pair[0]]
        let whole = ContextReadWalker.whole(units, caretAt: 2)
        #expect(whole.text == "ab")
        #expect(whole.caret == 1)
    }
}

@Suite struct ContextReadTests {
    /// The live client's shape over fakes: a token map, and the walker run on the elements the tokens resolve to.
    private final class FakeContextClient {
        var tokens = ElementTokens<FakeNode>(limit: 32) { $0 === $1 }
        let clock = StepClock()

        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) -> ContextRead {
            guard let target = tokens.element(for: token) else { return .empty }
            return ContextReadWalker.read(
                target: target, window: window.flatMap(tokens.element(for:)), options: options, clock: clock)
        }
    }

    @Test func aLongWalkKeepsTheTargetTokenResolvable() {
        let client = FakeContextClient()
        let target = FakeNode(clock: client.clock, role: "AXTextArea", value: "hi", selection: 2..<2)
        let leaves = (0..<300).map { FakeNode(clock: client.clock, title: "Name \($0)") }
        let window = FakeNode(clock: client.clock, role: "AXWindow", title: "Chat", children: leaves)
        let targetToken = client.tokens.token(for: target)
        let windowToken = client.tokens.token(for: window)
        // Other elements the session saw, close to the 32-entry limit.
        for _ in 0..<30 { _ = client.tokens.token(for: FakeNode(clock: client.clock)) }

        let read = client.contextRead(
            token: targetToken, window: windowToken, options: ContextReadOptions(screenNames: true, thread: true))
        #expect(read.thread.count == 200)
        #expect(client.tokens.element(for: targetToken) === target)
        #expect(client.tokens.element(for: windowToken) === window)
        #expect(client.tokens.entries.count == 32)
    }

    @Test func minting200TokensWouldEvictTheTarget() {
        var tokens = ElementTokens<FakeNode>(limit: 32) { $0 === $1 }
        let clock = StepClock()
        let target = FakeNode(clock: clock)
        let token = tokens.token(for: target)
        #expect(tokens.token(for: target) == token)
        for _ in 0..<200 { _ = tokens.token(for: FakeNode(clock: clock)) }
        #expect(tokens.element(for: token) == nil)
    }

    @Test func anUnknownTokenReadsNothing() {
        let client = FakeContextClient()
        let read = client.contextRead(
            token: ElementToken(rawValue: 999), window: nil, options: ContextReadOptions(around: true))
        #expect(read == .empty)
    }
}
