import Foundation
import HaloCore

/// Tag actions as text edits (design D13: the body is the source of truth). Paths
/// compare level by level through `TitleKey`, so `Project/Halo` and `project/halo`
/// are one tag. Tokens inside code, links and URLs are never touched, because the
/// edits work from `HaloMarkdown.parse`.
public enum TagEditor {
    /// Adds `path` to front matter `tags` (creating the front matter when the note
    /// has none), unless front matter already lists it.
    public static func adding(path: String, in text: String) -> TextChange {
        guard let path = normalized(path) else { return unchanged(text) }
        let document = HaloMarkdown.parse(text)
        if document.tags.contains(where: { $0.source == .frontMatter && matches($0.path, path, descendants: false) }) {
            return unchanged(text)
        }
        return frontMatterChange(in: text, FrontMatterEditor.addListValue(path, to: tagsKey(document), in: text))
    }

    /// Removes `path` (and, when asked, its descendants) from front matter `tags`,
    /// and turns each body `#path` token into plain text by dropping its `#`.
    public static func removing(path: String, includingDescendants: Bool, in text: String) -> TextChange {
        guard let path = normalized(path) else { return unchanged(text) }
        let document = HaloMarkdown.parse(text)
        var edits: [(range: NSRange, replacement: String)] = []
        for tag in document.tags where tag.source == .body && matches(tag.path, path, descendants: includingDescendants)
        {
            edits.append((NSRange(location: tag.range.location, length: 1), ""))
        }
        var updated = text
        let key = tagsKey(document)
        while let item = frontMatterItems(updated, key: key).first(where: {
            matches(normalized($0) ?? "", path, descendants: includingDescendants)
        }) {
            let next = FrontMatterEditor.removeListValue(item, from: key, in: updated)
            guard next != updated else { break }
            updated = next
        }
        if let difference = TextChange.difference(from: text, to: updated) { edits.append(difference) }
        return TextChange.applying(edits, to: text)
    }

    /// Renames `old` to `new` in front matter values and body `#tags`, descendants
    /// included (`#project/halo` becomes `#work/halo`). An invalid `new` path changes nothing.
    public static func renaming(from old: String, to new: String, in text: String) -> TextChange {
        guard let old = normalized(old), let new = normalized(new), isValidPath(new) else { return unchanged(text) }
        let units = Array(text.utf16)
        let oldLevels = old.split(separator: "/").count
        var edits: [(range: NSRange, replacement: String)] = []
        for tag in HaloMarkdown.parse(text).tags where matches(tag.path, old, descendants: true) {
            // The path as written ends the tag's range; rename only its first levels.
            let pathStart = tag.range.end - tag.path.utf16.count
            guard pathStart >= tag.range.location, units.string(NSRange(pathStart, tag.range.end)) == tag.path
            else { continue }
            let levels = tag.path.split(separator: "/", omittingEmptySubsequences: false)
            let prefix = levels.prefix(oldLevels).joined(separator: "/")
            edits.append((NSRange(location: pathStart, length: prefix.utf16.count), new))
        }
        return TextChange.applying(edits, to: text)
    }

    /// Obsidian's tag rules: letters, digits, marks, `_`, `-` and `/` between
    /// levels, no empty level, and at least one character that is not a digit.
    public static func isValidPath(_ path: String) -> Bool {
        let units = Array(("#" + path).utf16)
        guard let (found, range) = HaloInline.tag(units, at: 0, limit: units.count) else { return false }
        return range.length == units.count && found == path
    }

    // MARK: Helpers

    /// A path without a leading `#` or trailing `/`, or nil when empty.
    static func normalized(_ path: String) -> String? {
        var path = path.trimmingCharacters(in: .whitespaces)
        if path.hasPrefix("#") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? nil : path
    }

    /// Whether `path` is `target`, or under it when `descendants` is true, level by level.
    static func matches(_ path: String, _ target: String, descendants: Bool) -> Bool {
        let levels = path.split(separator: "/", omittingEmptySubsequences: false).map { TitleKey.make(String($0)) }
        let targetLevels = target.split(separator: "/", omittingEmptySubsequences: false).map {
            TitleKey.make(String($0))
        }
        guard levels.count >= targetLevels.count, Array(levels.prefix(targetLevels.count)) == targetLevels else {
            return false
        }
        return descendants || levels.count == targetLevels.count
    }

    /// The front matter key that holds tags: `tags`, or `tag` when only that is used.
    static func tagsKey(_ document: NoteDocument) -> String {
        let keys = Set(document.properties.map(\.nameKey))
        return !keys.contains("tags") && keys.contains("tag") ? "tag" : "tags"
    }

    /// The values of the tags property as written.
    static func frontMatterItems(_ text: String, key: String) -> [String] {
        guard let property = FrontMatterReader.read(text).first(where: { $0.nameKey == key }) else { return [] }
        switch property.value {
        case .scalar(let value): return [value]
        case .list(let items): return items
        default: return []
        }
    }

    static func frontMatterChange(in text: String, _ updated: String) -> TextChange {
        guard let difference = TextChange.difference(from: text, to: updated) else { return unchanged(text) }
        return TextChange.applying([difference], to: text)
    }

    static func unchanged(_ text: String) -> TextChange { TextChange(text: text, replacements: []) }
}
