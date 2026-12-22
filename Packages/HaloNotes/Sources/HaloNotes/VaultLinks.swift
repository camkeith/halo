import Foundation
import HaloCore

/// One link occurrence after title allocation. `range` is in the rewritten text.
public struct VaultOccurrence: Sendable, Equatable {
    public var range: NSRange
    /// The note path the source wrote, without a Markdown fragment.
    public var written: String
    public var status: Status

    public enum Status: Sendable, Equatable {
        /// The occurrence names one imported note, by that note's allocated title.
        case resolved(String)
        case tied
        case unresolved
    }

    public init(range: NSRange, written: String, status: Status) {
        self.range = range
        self.written = written
        self.status = status
    }
}

/// Where one vault link occurrence points, before any title suffix is applied.
public enum VaultLinkTarget: Sendable, Equatable {
    /// One source note, as a `/`-separated path relative to the vault root.
    case note(String)
    /// More than one note matches equally. The occurrence stays unresolved.
    case tied
    /// No note in the batch matches, or the path would leave the vault.
    case unresolved
}

/// Resolves Obsidian-style link targets against a batch of source notes.
/// Explicit paths are vault-root relative, except `./` and `../`, which start
/// at the referring note's folder. A bare name uses the shortest path, and the
/// note nearest the referrer when two paths are equally short.
public enum VaultLinks {
    public static func resolve(_ target: String, from referring: String, among notes: [String]) -> VaultLinkTarget {
        SourceIndex(notes).resolve(target, from: referring)
    }

    struct SourceIndex {
        private struct Candidate {
            let path: String
            let components: [String]
        }

        private var byPath: [[String]: [String]] = [:]
        private var byName: [String: [Candidate]] = [:]

        init(_ paths: [String]) {
            for path in paths {
                guard let components = normalize(path, from: ""), let name = noteKey(components.last ?? "") else {
                    continue
                }
                byPath[keys(components), default: []].append(path)
                byName[name, default: []].append(Candidate(path: path, components: components))
            }
        }

        func resolve(_ target: String, from referring: String) -> VaultLinkTarget {
            guard !target.isEmpty, !target.hasPrefix("/"), Link.scheme(of: target) == nil else { return .unresolved }
            if isExplicit(target) {
                guard let wanted = normalize(target, from: referring), let matches = byPath[keys(wanted)] else {
                    return .unresolved
                }
                return matches.count == 1 ? .note(matches[0]) : .tied
            }
            guard let name = noteKey(target), let matches = byName[name] else { return .unresolved }
            guard matches.count > 1 else { return .note(matches[0].path) }
            let here = folder(of: referring)
            var best: (Int, Int, Int)?
            var answer: VaultLinkTarget = .unresolved
            for match in matches {
                let rank = (
                    match.components.count, distance(match.components, from: here), match.path.utf8.count
                )
                if let best {
                    if rank == best { answer = .tied }
                    if rank >= best { continue }
                }
                best = rank
                answer = .note(match.path)
            }
            return answer
        }

        func resolveAttachment(_ target: String, from referring: String, syntax: Link.Syntax) -> VaultLinkTarget {
            guard !target.hasPrefix("/"), Link.scheme(of: target) == nil else { return .unresolved }
            if syntax == .markdown, !target.hasPrefix("./"), !target.hasPrefix("../") {
                return resolve("./" + target, from: referring)
            }
            return resolve(target, from: referring)
        }
    }

    /// Assigns titles, then rewrites resolved links to those titles. Resolution uses
    /// the source paths, so a folder suffix does not change which note a link means.
    public static func rewritingImport(
        in text: String, from referring: String, notes: [String], taken: Set<String> = []
    ) -> TextChange {
        importing(in: text, from: referring, notes: notes, taken: taken).change
    }

    /// The rewrite plus every note occurrence, including ties and misses. A tie, a miss,
    /// or a replacement that would break wiki syntax stays unresolved in the text.
    public static func importing(
        in text: String, from referring: String, notes: [String], taken: Set<String> = []
    ) -> (change: TextChange, occurrences: [VaultOccurrence]) {
        let titles = Dictionary(
            uniqueKeysWithValues: VaultTitles.assign(notes, taken: taken).map { ($0.path, $0.title) })
        return importing(in: text, from: referring, index: SourceIndex(notes), titles: titles)
    }

    static func importing(
        in text: String, from referring: String, index: SourceIndex, titles: [String: String]
    ) -> (change: TextChange, occurrences: [VaultOccurrence]) {
        reviewing(
            in: text, resolve: { target, _ in index.resolve(target, from: referring) },
            renamed: { titles[$0] ?? $0 })
    }

    /// Replaces only the given ranges. Bytes outside them, including line endings, stay put.
    public static func rewriting(_ edits: [(range: NSRange, replacement: String)], in text: String) -> TextChange {
        TextChange.applying(edits, to: text)
    }

    /// Rewrites resolved wikilink, embed and Markdown note targets. Anchors, labels,
    /// code and every other byte stay as written. A tie, a miss, a URL, or a wiki
    /// target that would break the link syntax is left unchanged. Markdown destinations
    /// and YAML property values are escaped for their own syntax.
    public static func rewritingResolved(
        in text: String, from referring: String, among notes: [String], renamed: (String) -> String
    ) -> TextChange {
        let index = SourceIndex(notes)
        return reviewing(in: text, resolve: { target, _ in index.resolve(target, from: referring) }, renamed: renamed)
            .change
    }

    /// Resolves the already reviewed attachments and leaves previously classified note occurrences alone.
    public static func importingAttachments(
        in text: String, from referring: String, names: [String: String], preserving noteRanges: Set<NSRange>
    ) -> (change: TextChange, occurrences: [VaultOccurrence]) {
        let index = SourceIndex(Array(names.keys))
        return reviewing(
            in: text, resolve: { index.resolveAttachment($0, from: referring, syntax: $1) },
            include: { !noteRanges.contains($0) }, renamed: { names[$0] ?? $0 })
    }

    private static func reviewing(
        in text: String, resolve: (String, Link.Syntax) -> VaultLinkTarget, include: (NSRange) -> Bool = { _ in true },
        renamed: (String) -> String
    ) -> (change: TextChange, occurrences: [VaultOccurrence]) {
        let units = Array(text.utf16)
        var edits: [(range: NSRange, replacement: String)] = []
        var pending: [(range: NSRange, written: String, status: VaultOccurrence.Status)] = []
        for link in HaloMarkdown.parse(text).links {
            guard include(link.targetRange), let target = resolvableTarget(link) else { continue }
            switch resolve(target, link.syntax) {
            case .note(let path):
                let title = renamed(path)
                if let replacement = escapedReplacement(link, title: title, units: units) {
                    edits.append(replacement)
                    pending.append((replacement.range, target, .resolved(title)))
                } else {
                    // A misplaced link can have an empty target range, which names no link to the store.
                    let range = link.targetRange.length > 0 ? link.targetRange : link.range
                    pending.append((range, target, .unresolved))
                }
            case .tied:
                pending.append((link.targetRange, target, .tied))
            case .unresolved:
                pending.append((link.targetRange, target, .unresolved))
            }
        }
        let change = rewriting(edits, in: text)
        let occurrences = pending.map { item in
            VaultOccurrence(
                range: shifted(item.range, by: change.replacements), written: item.written, status: item.status)
        }
        return (change, occurrences)
    }

    private static func shifted(_ range: NSRange, by replacements: [TextChange.Replacement]) -> NSRange {
        if let match = replacements.first(where: { $0.original == range }) { return match.updated }
        let delta = replacements.reduce(0) { partial, edit in
            edit.original.end <= range.location ? partial + edit.updated.length - edit.original.length : partial
        }
        return NSRange(location: range.location + delta, length: range.length)
    }

    /// The note path a link names, without a Markdown fragment. A link with no note key (a web or mail address in
    /// Markdown syntax, `[x](/)`) is not a note occurrence: the index writes no link for it, and the store refuses an
    /// import that has an occurrence without one.
    /// A reference link can be classified, but its whole span is not a destination to replace.
    static func resolvableTarget(_ link: Link) -> String? {
        guard link.targetKey != nil else { return nil }
        switch link.syntax {
        case .autolink, .url:
            return nil
        case .wikilink:
            return link.target.isEmpty ? nil : link.target
        case .markdown:
            let path = link.target.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            let decoded = path.removingPercentEncoding ?? path
            return decoded.isEmpty ? nil : decoded
        }
    }

    private static func escapedReplacement(
        _ link: Link, title: String, units: [UInt16]
    ) -> (range: NSRange, replacement: String)? {
        guard !title.isEmpty, link.holdsTarget(in: units) else { return nil }
        switch link.syntax {
        case .autolink, .url:
            return nil
        case .wikilink:
            let written = withExtension(title, matching: link.target)
            guard isSafeTarget(written) else { return nil }
            let escaped: String
            if case .property = link.kind {
                escaped = LinkRewriter.quoted(written, before: link.range.location, in: units)
            } else {
                escaped = written
            }
            return (link.targetRange, escaped)
        case .markdown:
            let (path, fragment) = splitFragment(link.target)
            let decoded = path.removingPercentEncoding ?? path
            let written = withExtension(title, matching: decoded)
            let angled = units[link.targetRange.location - 1] == Unit.lessThan
            let replacement = (angled ? angleSafe(written) : percentEncode(written)) + fragment
            guard Link.destination(replacement, angled: angled) == replacement else { return nil }
            return (link.targetRange, replacement)
        }
    }

    private static func withExtension(_ title: String, matching path: String) -> String {
        path.lowercased().hasSuffix(".md") ? title + ".md" : title
    }

    private static func splitFragment(_ target: String) -> (path: String, fragment: String) {
        guard let hash = target.firstIndex(of: "#") else { return (target, "") }
        return (String(target[..<hash]), String(target[hash...]))
    }

    /// A destination that is not wrapped in `<...>` ends at whitespace or an unbalanced parenthesis.
    private static func percentEncode(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    /// Inside `<...>`, only `>` would end the destination early.
    private static func angleSafe(_ path: String) -> String {
        path.replacingOccurrences(of: ">", with: "%3E")
    }

    private static func isSafeTarget(_ text: String) -> Bool {
        !text.isEmpty && !text.contains { "[]|#\n\r".contains($0) }
    }

    private static func folder(of path: String) -> [String] {
        path.split(separator: "/").dropLast().map(String.init)
    }

    /// Steps up to the shared folder, then down to the note.
    private static func distance(_ components: [String], from here: [String]) -> Int {
        let parent = components.dropLast().map { TitleKey.make($0) }
        let folder = here.map { TitleKey.make($0) }
        var shared = 0
        while shared < parent.count, shared < folder.count, parent[shared] == folder[shared] { shared += 1 }
        return (parent.count - shared) + (folder.count - shared)
    }

    private static func isExplicit(_ target: String) -> Bool {
        target.contains("/") || target.hasPrefix(".")
    }

    /// Components relative to the vault root. Nil when the path leaves the root.
    private static func normalize(_ path: String, from referring: String) -> [String]? {
        var stack: [String] = []
        if path.hasPrefix("./") || path.hasPrefix("../") {
            let folder = referring.split(separator: "/").dropLast().map(String.init)
            stack.append(contentsOf: folder)
        }
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
                continue
            }
            if part.contains("\0") { return nil }
            stack.append(String(part))
        }
        return stack.isEmpty ? nil : stack
    }

    private static func keys(_ components: [String]) -> [String] {
        components.compactMap(noteKey)
    }

    private static func noteKey(_ name: String) -> String? {
        var name = name
        if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        let key = TitleKey.make(name)
        return key.isEmpty ? nil : key
    }
}
