import ApplicationServices
import Foundation

/// A text range another app reports through Accessibility is untrusted: it may be another CF type, another kind of
/// `AXValue`, negative, past the end of the text, or large enough that its end overflows. Every read of
/// `kAXSelectedTextRangeAttribute` goes through here, so a hostile or buggy app gets nil instead of crashing Halo.
public enum AXTextRange {
    /// The UTF-16 range for `location` and `length`, or nil when either is negative, the end overflows, or it ends
    /// past `textLength` (when the caller knows it).
    public static func range(location: Int, length: Int, textLength: Int? = nil) -> Range<Int>? {
        guard location >= 0, length >= 0 else { return nil }
        let (end, overflow) = location.addingReportingOverflow(length)
        guard !overflow else { return nil }
        if let textLength, end > textLength { return nil }
        return location..<end
    }

    /// The range inside an attribute value, checked as `range(location:length:textLength:)` does; nil for anything
    /// that is not an `AXValue` holding a `CFRange`.
    public static func range(of value: CFTypeRef?, textLength: Int? = nil) -> Range<Int>? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        // The type ID check above makes this cast safe.
        let ax = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(ax) == .cfRange else { return nil }
        var raw = CFRange()
        guard AXValueGetValue(ax, .cfRange, &raw) else { return nil }
        return range(location: raw.location, length: raw.length, textLength: textLength)
    }
}
