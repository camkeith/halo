import Foundation
import HaloCore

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
        let indexed = notes.compactMap { path -> (path: String, components: [String])? in
            guard let components = normalize(path, from: "") else { return nil }
            return (path, components)
        }
        if target.isEmpty || Link.scheme(of: target) != nil { return .unresolved }
        if isExplicit(target) {
            guard let wanted = normalize(target, from: referring) else { return .unresolved }
            let matches = indexed.filter { keys($0.components) == keys(wanted) }
            if matches.count == 1, let only = matches.first { return .note(only.path) }
            return matches.isEmpty ? .unresolved : .tied
        }
        guard let name = noteKey(target) else { return .unresolved }
        let here = folder(of: referring)
        let matches = indexed.filter { noteKey($0.components.last ?? "") == name }
        let shortest = matches.min { lhs, rhs in
            if lhs.components.count != rhs.components.count { return lhs.components.count < rhs.components.count }
            let left = distance(lhs.components, from: here)
            let right = distance(rhs.components, from: here)
            if left != right { return left < right }
            return lhs.path.utf8.count < rhs.path.utf8.count
        }
        guard let shortest else { return .unresolved }
        let winners = matches.filter {
            $0.components.count == shortest.components.count
                && distance($0.components, from: here) == distance(shortest.components, from: here)
                && $0.path.utf8.count == shortest.path.utf8.count
        }
        if winners.count == 1, let only = winners.first { return .note(only.path) }
        return .tied
    }

    /// Assigns titles, then rewrites resolved links to those titles. Resolution uses
    /// the source paths, so a folder suffix does not change which note a link means.
    public static func rewritingImport(
        in text: String, from referring: String, notes: [String], taken: Set<String> = []
    ) -> TextChange {
        let titles = Dictionary(
            uniqueKeysWithValues: VaultTitles.assign(notes, taken: taken).map { ($0.path, $0.title) })
        return rewritingResolved(in: text, from: referring, among: notes) { titles[$0] ?? $0 }
    }

    /// Replaces only the given ranges. Bytes outside them, including line endings, stay put.
    public static func rewriting(_ edits: [(range: NSRange, replacement: String)], in text: String) -> TextChange {
        TextChange.applying(edits, to: text)
    }

    /// Rewrites resolved wikilink and embed targets. Anchors, labels and code stay as written.
    /// A tie, a miss, or a replacement that would break the link syntax is left unchanged.
    public static func rewritingResolved(
        in text: String, from referring: String, among notes: [String], renamed: (String) -> String
    ) -> TextChange {
        var edits: [(range: NSRange, replacement: String)] = []
        for link in HaloMarkdown.parse(text).links where link.syntax == .wikilink {
            guard case .note(let path) = resolve(link.target, from: referring, among: notes) else { continue }
            let next = renamed(path)
            guard isSafeTarget(next) else { continue }
            edits.append((link.targetRange, next))
        }
        return rewriting(edits, in: text)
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
