import ApplicationServices
import Foundation

/// Which fields one context read asks for (add-personalization D8). Each is set only when a setting that uses it is
/// on; a read with every field off is not made.
public struct ContextReadOptions: Sendable, Equatable {
    /// 16 UTF-16 units before and 8 after the caret (cleanup's caret context), only for an empty selection.
    public var caret: Bool
    /// 1,500 units before and 500 after the caret (over a selection, after its start): screen names, and the anchors
    /// of the learning record (D12).
    public var around: Bool
    /// The focused window's title (Use names on screen).
    public var screenNames: Bool
    /// The conversation's static texts and titles (Use names on screen in an allowlisted messaging app).
    public var thread: Bool
    /// The field's text, 4,000 units each side of the caret, for learning from the same field (D12).
    public var learn: Bool

    public init(
        caret: Bool = false, around: Bool = false, screenNames: Bool = false, thread: Bool = false,
        learn: Bool = false
    ) {
        self.caret = caret
        self.around = around
        self.screenNames = screenNames
        self.thread = thread
        self.learn = learn
    }

    /// No field is wanted, so no read is made.
    public var isEmpty: Bool { !caret && !around && !screenNames && !thread && !learn }
}

/// The text just before and after the caret.
public struct ContextCaret: Sendable, Equatable {
    public var before: String
    public var after: String

    public init(before: String, after: String) {
        self.before = before
        self.after = after
    }
}

/// What one context read found (D8). Memory only: never logged or stored, and nothing of it is sent over XPC except
/// the screen names taken from it, as boost terms (D6).
public struct ContextRead: Sendable, Equatable {
    public var caret: ContextCaret?
    /// Up to 1,500 units before and 500 after the caret.
    public var around: String?
    /// The units of `around` that come before the caret, so the learning anchors split at the caret.
    public var aroundCaret: Int?
    public var windowTitle: String?
    public var thread: [String]
    /// Up to 4,000 units each side of the caret.
    public var fieldRegion: String?

    public init(
        caret: ContextCaret? = nil, around: String? = nil, aroundCaret: Int? = nil, windowTitle: String? = nil,
        thread: [String] = [], fieldRegion: String? = nil
    ) {
        self.caret = caret
        self.around = around
        self.aroundCaret = aroundCaret
        self.windowTitle = windowTitle
        self.thread = thread
        self.fieldRegion = fieldRegion
    }

    public static let empty = ContextRead()
}

/// One accessibility element as the context read walks it. The live adapter wraps an `AXUIElement`; tests use a tree
/// of fakes. Every call but `setTimeout` is one synchronous AX message.
public protocol ContextNode {
    /// Sets this element's messaging timeout in seconds; 0 restores the global one.
    func setTimeout(_ seconds: Double)
    func role() -> String?
    func title() -> String?
    /// The element's whole value. The walker asks for it only on a thread's static texts, never on the target.
    func value() -> String?
    func children() -> [Self]
    /// The selection in UTF-16 units.
    func selectedRange() -> Range<Int>?
    func characterCount() -> Int?
    /// The UTF-16 units of a range (`kAXStringForRangeParameterizedAttribute`).
    func units(in range: Range<Int>) -> [UInt16]?
}

/// The context read's walk (D8), pure over `ContextNode` and an injected clock: a 60 ms budget, each element's
/// messaging timeout set to the remaining budget (at least 10 ms) before it is messaged, text read by ranges around
/// the caret, and a breadth-first thread walk of at most 200 elements and 30 ms. A call that runs past the budget ends
/// the read, and what was read by then is returned.
public enum ContextReadWalker {
    public static let budget: Duration = .milliseconds(60)
    public static let minimumTimeout: Duration = .milliseconds(10)
    public static let threadBudget: Duration = .milliseconds(30)
    public static let threadElementLimit = 200
    public static let caretBefore = 16
    public static let caretAfter = 8
    public static let aroundBefore = 1_500
    public static let aroundAfter = 500
    public static let fieldBefore = 4_000
    public static let fieldAfter = 4_000

    public static func read<Node: ContextNode>(
        target: Node, window: Node?, options: ContextReadOptions, clock: any AXReaderClock
    ) -> ContextRead {
        var read = ContextRead()
        guard !options.isEmpty else { return read }
        let deadline = clock.now() + budget
        defer {
            target.setTimeout(0)
            window?.setTimeout(0)
        }

        /// Sets the element's timeout from the time left before `limit`, or nil when none is left.
        func message<Value>(_ node: Node, before limit: ContinuousClock.Instant, _ call: () -> Value?) -> Value? {
            let remaining = limit - clock.now()
            guard remaining > .zero else { return nil }
            node.setTimeout(seconds(max(remaining, minimumTimeout)))
            return call()
        }
        func expired() -> Bool { clock.now() >= deadline }

        // The selection must lie inside the field: an app's range is not trusted (NSNotFound, past the end), and
        // the arithmetic below never adds to a bound before it is clamped to the field's length.
        if options.caret || options.around || options.learn,
            let selection = message(target, before: deadline, { target.selectedRange() }),
            let count = message(target, before: deadline, { target.characterCount() }),
            selection.lowerBound >= 0, selection.upperBound <= count
        {
            // Over a selection both limits count from its start, so a selected document is never read whole.
            func text(before: Int, after: Int) -> (text: String, caret: Int)? {
                let start = selection.lowerBound - min(before, selection.lowerBound)
                let end = selection.lowerBound + min(after, count - selection.lowerBound)
                guard end > start, let units = message(target, before: deadline, { target.units(in: start..<end) })
                else { return nil }
                return whole(units, caretAt: selection.lowerBound - start)
            }
            // Cleanup's caret context is never read over a selection (CLAUDE.md section 8).
            if options.caret, selection.isEmpty, let caret = text(before: caretBefore, after: caretAfter) {
                let units = Array(caret.text.utf16)
                read.caret = ContextCaret(
                    before: String(decoding: units[..<caret.caret], as: UTF16.self),
                    after: String(decoding: units[caret.caret...], as: UTF16.self))
            }
            if options.around, !expired(), let around = text(before: aroundBefore, after: aroundAfter) {
                read.around = around.text
                read.aroundCaret = around.caret
            }
            if options.learn, !expired(), let field = text(before: fieldBefore, after: fieldAfter) {
                read.fieldRegion = field.text
            }
        }
        if options.screenNames, let window, !expired() {
            read.windowTitle = message(window, before: deadline) { window.title() }.flatMap(nonEmpty)
        }
        if options.thread, let window, !expired() {
            read.thread = thread(of: window, deadline: min(deadline, clock.now() + threadBudget), clock: clock)
        }
        return read
    }

    /// The static texts and titles of a breadth-first walk of the window.
    private static func thread<Node: ContextNode>(
        of window: Node, deadline: ContinuousClock.Instant, clock: any AXReaderClock
    ) -> [String] {
        var lines: [String] = []
        var queue = [window]
        var next = 0
        while next < queue.count, next < threadElementLimit {
            let node = queue[next]
            next += 1
            func message<Value>(_ call: () -> Value?) -> Value? {
                let remaining = deadline - clock.now()
                guard remaining > .zero else { return nil }
                node.setTimeout(seconds(max(remaining, minimumTimeout)))
                return call()
            }
            guard clock.now() < deadline else { break }
            let role = message { node.role() }
            let text = role == "AXStaticText" ? message { node.value() } : message { node.title() }
            if let line = text.flatMap(nonEmpty) { lines.append(line) }
            if queue.count < threadElementLimit, let children = message({ node.children() }) {
                queue += children.prefix(threadElementLimit - queue.count)
            }
        }
        return lines
    }

    /// Decodes the units without half a surrogate pair at either end, and moves the caret offset with the trim.
    static func whole(_ units: [UInt16], caretAt caret: Int) -> (text: String, caret: Int) {
        var slice = units[...]
        var caret = min(max(caret, 0), units.count)
        if let first = slice.first, UTF16.isTrailSurrogate(first) {
            slice = slice.dropFirst()
            caret = max(caret - 1, 0)
        }
        if let last = slice.last, UTF16.isLeadSurrogate(last) { slice = slice.dropLast() }
        caret = min(caret, slice.count)
        return (String(decoding: slice, as: UTF16.self), caret)
    }

    private static func nonEmpty(_ text: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

#if !HALO_APP_STORE
    /// The live adapter from `AXUIElement` to `ContextNode`, used only inside `LiveAccessibilityClient`'s queue. It holds
    /// raw elements and never mints `ElementToken`s, so a walk cannot evict the session's target from the token map.
    struct AXContextNode: ContextNode {
        let element: AXUIElement

        func setTimeout(_ seconds: Double) {
            AXUIElementSetMessagingTimeout(element, Float(seconds))
        }

        func role() -> String? { string(kAXRoleAttribute) }
        func title() -> String? { string(kAXTitleAttribute) }
        func value() -> String? { string(kAXValueAttribute) }

        func children() -> [AXContextNode] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
                let array = value as? [AnyObject]
            else { return [] }
            return array.compactMap { item in
                guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
                return AXContextNode(element: item as! AXUIElement)
            }
        }

        func selectedRange() -> Range<Int>? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
                let value, CFGetTypeID(value) == AXValueGetTypeID()
            else { return nil }
            var range = CFRange()
            guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0,
                range.location <= Int.max - range.length
            else { return nil }
            return range.location..<(range.location + range.length)
        }

        func characterCount() -> Int? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &value) == .success
            else { return nil }
            return (value as? NSNumber)?.intValue
        }

        func units(in range: Range<Int>) -> [UInt16]? {
            var cfRange = CFRange(location: range.lowerBound, length: range.count)
            guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
            var value: CFTypeRef?
            guard
                AXUIElementCopyParameterizedAttributeValue(
                    element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
                let value, CFGetTypeID(value) == CFStringGetTypeID()
            else { return nil }
            let string = value as! CFString
            let length = CFStringGetLength(string)
            var units = [UInt16](repeating: 0, count: length)
            CFStringGetCharacters(string, CFRange(location: 0, length: length), &units)
            return units
        }

        private func string(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value as? String
        }
    }
#endif
