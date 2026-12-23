import Foundation
import HaloCore

/// Rewrites links after a note is renamed (design D9, rename-safe).
public enum LinkRewriter {
    /// Points every `[[old...]]`, `![[old...]]` and link-valued property whose target
    /// key equals `old`'s title key at `new`. Heading and block anchors and display
    /// text stay as written (display text equal to the old title too, as Obsidian
    /// does); a `.md` extension stays. Links inside code, links to aliases and
    /// same-note links (`[[#Heading]]`) are not touched.
    public static func renaming(from old: String, to new: String, in text: String) -> TextChange {
        guard let oldKey = HaloInline.noteKey(old) else { return TextChange(text: text, replacements: []) }
        let units = Array(text.utf16)
        var edits: [(range: NSRange, replacement: String)] = []
        for link in HaloMarkdown.parse(text).links
        where link.syntax == .wikilink && link.targetKey == oldKey && link.holdsTarget(in: units) {
            var target = new
            if link.target.lowercased().hasSuffix(".md") { target += ".md" }
            if case .property = link.kind { target = quoted(target, before: link.range.location, in: units) }
            edits.append((link.targetRange, target))
        }
        return TextChange.applying(edits, to: text)
    }

    /// Escapes a property link's target for the YAML quotes around the link, if any.
    static func quoted(_ target: String, before offset: Int, in units: [UInt16]) -> String {
        guard offset > 0 else { return target }
        switch units[offset - 1] {
        case Unit.quote:
            return target.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        case Unit.apostrophe:
            return target.replacingOccurrences(of: "'", with: "''")
        default:
            return target
        }
    }
}
