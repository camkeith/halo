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

/// A point, size or rectangle another app reports through Accessibility is untrusted too: a NaN or infinite origin,
/// or a negative or endless size, would reach `NSWindow.setFrame`, which raises on a non-finite frame.
public enum AXScreenRect {
    /// The rectangle inside an attribute value of `type` (`.cgPoint`, `.cgSize` or `.cgRect`), or nil for anything
    /// else, or for one that `isUsable` refuses. A point is a rectangle of size zero, a size one at the origin.
    public static func rect(of value: CFTypeRef?, _ type: AXValueType) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        // The type ID check above makes this cast safe.
        let ax = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(ax) == type else { return nil }
        var result: CGRect
        switch type {
        case .cgPoint:
            var point = CGPoint.zero
            guard AXValueGetValue(ax, type, &point) else { return nil }
            result = CGRect(origin: point, size: .zero)
        case .cgSize:
            var size = CGSize.zero
            guard AXValueGetValue(ax, type, &size) else { return nil }
            result = CGRect(origin: .zero, size: size)
        case .cgRect:
            result = .null
            guard AXValueGetValue(ax, type, &result) else { return nil }
        default: return nil
        }
        return isUsable(result) ? result : nil
    }

    /// Every edge finite, the size not negative, and not `CGRect.infinite` (whose huge fields are finite). Checked on
    /// the raw fields, because `CGRect`'s own accessors standardize a negative size and pass NaN through.
    public static func isUsable(_ rect: CGRect) -> Bool {
        let parts = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
        return parts.allSatisfy(\.isFinite) && rect.size.width >= 0 && rect.size.height >= 0 && !rect.isInfinite
            && (rect.origin.x + rect.size.width).isFinite && (rect.origin.y + rect.size.height).isFinite
    }
}
