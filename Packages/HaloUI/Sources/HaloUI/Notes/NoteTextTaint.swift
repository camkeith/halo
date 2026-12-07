import AppKit

/// Where a span of note text came from (design D8). The raw values match HaloData's
/// `TaintLabel`, so the App converts runs by raw value; HaloUI never imports the store.
public enum EditorTaint: String, Sendable, Codable, CaseIterable {
    case firstParty = "first-party"
    case mixed
    case thirdParty = "third-party"
}

/// A half-open span of UTF-16 units with its taint. Lists of runs omit first-party text.
public struct EditorTaintRun: Sendable, Equatable, Codable {
    public var start: Int
    public var end: Int
    public var label: EditorTaint

    public init(start: Int, end: Int, label: EditorTaint) {
        self.start = start
        self.end = end
        self.label = label
    }
}

extension NSAttributedString.Key {
    /// The provenance of every character in a note editor: an `EditorTaint` raw value.
    public static let haloTaint = NSAttributedString.Key("io.github.camkeith.halo.taint")
}

/// Taint as an editor attribute (design D8): every character carries `.haloTaint`,
/// typing attributes carry first-party, and runs convert to and from attributes.
public enum NoteTextTaint {
    /// The taint at `offset`; text with no attribute counts as first-party.
    public static func taint(at offset: Int, in text: NSAttributedString) -> EditorTaint {
        guard offset >= 0, offset < text.length,
            let raw = text.attribute(.haloTaint, at: offset, effectiveRange: nil) as? String
        else { return .firstParty }
        return EditorTaint(rawValue: raw) ?? .thirdParty
    }

    /// The merged runs that are not first-party, in order.
    public static func runs(in text: NSAttributedString, range: NSRange? = nil) -> [EditorTaintRun] {
        let scope = range ?? NSRange(location: 0, length: text.length)
        var runs: [EditorTaintRun] = []
        text.enumerateAttribute(.haloTaint, in: scope) { value, span, _ in
            let label = (value as? String).map { EditorTaint(rawValue: $0) ?? .thirdParty } ?? .firstParty
            guard label != .firstParty, span.length > 0 else { return }
            let start = span.location - scope.location
            let end = start + span.length
            if var last = runs.last, last.end == start, last.label == label {
                last.end = end
                runs[runs.count - 1] = last
            } else {
                runs.append(EditorTaintRun(start: start, end: end, label: label))
            }
        }
        return runs
    }

    /// Marks `range` first-party, then each run (offsets relative to `range.location`).
    public static func apply(_ runs: [EditorTaintRun], to text: NSMutableAttributedString, in range: NSRange? = nil) {
        let scope = range ?? NSRange(location: 0, length: text.length)
        guard scope.length > 0 else { return }
        text.addAttribute(.haloTaint, value: EditorTaint.firstParty.rawValue, range: scope)
        for run in runs {
            let start = max(0, run.start)
            let end = min(scope.length, run.end)
            guard start < end, run.label != .firstParty else { continue }
            text.addAttribute(
                .haloTaint, value: run.label.rawValue,
                range: NSRange(location: scope.location + start, length: end - start))
        }
    }

    /// The ranges that are not first-party, for the margin rule and the rotor.
    public static func foreignRanges(in text: NSAttributedString) -> [NSRange] {
        runs(in: text).map { NSRange(location: $0.start, length: $0.end - $0.start) }
    }
}
