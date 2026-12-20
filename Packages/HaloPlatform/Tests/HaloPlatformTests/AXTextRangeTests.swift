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

    /// Bounds from another app (audit B1): a NaN or endless origin or size, or a negative size, is refused for every
    /// value type, so it never reaches the panel's frame.
    @Test func boundsThatAreNotFiniteAreRefused() throws {
        func rect(_ value: CGRect) -> CGRect? {
            var raw = value
            return AXScreenRect.rect(of: AXValueCreate(.cgRect, &raw), .cgRect)
        }
        #expect(rect(CGRect(x: 1, y: 2, width: 3, height: 4)) == CGRect(x: 1, y: 2, width: 3, height: 4))
        #expect(rect(CGRect(x: 1, y: 2, width: 0, height: 0)) == CGRect(x: 1, y: 2, width: 0, height: 0))
        let nan = CGFloat.nan
        let infinity = CGFloat.infinity
        for bad in [
            CGRect(x: nan, y: nan, width: 120, height: 18), CGRect(x: 10, y: nan, width: 1, height: 1),
            CGRect(x: infinity, y: 10, width: 1, height: 1), CGRect(x: 10, y: -infinity, width: 1, height: 1),
            CGRect(x: 10, y: 10, width: nan, height: 1), CGRect(x: 10, y: 10, width: 1, height: infinity),
            CGRect(x: 10, y: 10, width: -5, height: 1), .infinite, .null,
            CGRect(x: CGFloat.greatestFiniteMagnitude, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 1),
        ] {
            #expect(rect(bad) == nil, "\(bad)")
        }
        var point = CGPoint(x: nan, y: 4)
        #expect(AXScreenRect.rect(of: AXValueCreate(.cgPoint, &point), .cgPoint) == nil)
        var finitePoint = CGPoint(x: 3, y: 4)
        #expect(AXScreenRect.rect(of: AXValueCreate(.cgPoint, &finitePoint), .cgPoint)?.origin == finitePoint)
        var size = CGSize(width: infinity, height: 4)
        #expect(AXScreenRect.rect(of: AXValueCreate(.cgSize, &size), .cgSize) == nil)
        var negative = CGSize(width: -3, height: 4)
        #expect(AXScreenRect.rect(of: AXValueCreate(.cgSize, &negative), .cgSize) == nil)
        // Another type than asked for, or not an AXValue at all.
        var range = CFRange(location: 1, length: 2)
        #expect(AXScreenRect.rect(of: AXValueCreate(.cfRange, &range), .cgRect) == nil)
        #expect(AXScreenRect.rect(of: "1,2,3,4" as CFString, .cgRect) == nil)
        #expect(AXScreenRect.rect(of: nil, .cgRect) == nil)
    }
}
