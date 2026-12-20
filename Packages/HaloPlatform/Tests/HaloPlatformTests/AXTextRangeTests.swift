import ApplicationServices
import Foundation
import Testing

@testable import HaloPlatform

/// Ranges another app reports are untrusted (security review of 42011b00d): none of these may trap.
struct AXTextRangeTests {
    @Test func aPlainRangeReads() {
        #expect(AXTextRange.range(location: 6, length: 5) == 6..<11)
        #expect(AXTextRange.range(location: 0, length: 0) == 0..<0)
        #expect(AXTextRange.range(location: 6, length: 5, textLength: 11) == 6..<11)
    }

    @Test func negativeValuesAreRefused() {
        #expect(AXTextRange.range(location: -1, length: 5) == nil)
        #expect(AXTextRange.range(location: 3, length: -1) == nil)
        #expect(AXTextRange.range(location: .min, length: .min) == nil)
    }

    @Test func anEndThatOverflowsIsRefused() {
        #expect(AXTextRange.range(location: .max, length: 1) == nil)
        #expect(AXTextRange.range(location: 1, length: .max) == nil)
        #expect(AXTextRange.range(location: .max / 2 + 1, length: .max / 2 + 1) == nil)
        #expect(AXTextRange.range(location: .max, length: 0) == Int.max..<Int.max)
    }

    @Test func aRangePastTheTextIsRefused() {
        #expect(AXTextRange.range(location: 6, length: 6, textLength: 11) == nil)
        #expect(AXTextRange.range(location: 12, length: 0, textLength: 11) == nil)
        #expect(AXTextRange.range(location: 11, length: 0, textLength: 11) == 11..<11)
        #expect(AXTextRange.range(location: 0, length: 1, textLength: 0) == nil)
    }

    @Test func onlyAnAXValueHoldingACFRangeIsRead() throws {
        var raw = CFRange(location: 2, length: 3)
        let range = try #require(AXValueCreate(.cfRange, &raw))
        #expect(AXTextRange.range(of: range) == 2..<5)
        #expect(AXTextRange.range(of: range, textLength: 4) == nil)
        var point = CGPoint(x: 2, y: 3)
        #expect(AXTextRange.range(of: AXValueCreate(.cgPoint, &point)) == nil)
        #expect(AXTextRange.range(of: "2..<5" as CFString) == nil)
        #expect(AXTextRange.range(of: 5 as CFNumber) == nil)
        #expect(AXTextRange.range(of: nil) == nil)
        var huge = CFRange(location: .max, length: .max)
        #expect(AXTextRange.range(of: AXValueCreate(.cfRange, &huge)) == nil)
        var negative = CFRange(location: -4, length: 2)
        #expect(AXTextRange.range(of: AXValueCreate(.cfRange, &negative)) == nil)
    }
}
