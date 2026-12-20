import Foundation
import HaloCore

/// The Halo title chosen for one source note. Allocation happens before link suffixes
/// are written, so a link can still name the source path.
public struct VaultTitleAssignment: Sendable, Equatable {
    public var path: String
    public var title: String

    public init(path: String, title: String) {
        self.path = path
        self.title = title
    }
}

/// Gives each imported note a title that does not collide with a live note or another
/// file in the same batch. Collisions take a folder-path suffix, then a number.
public enum VaultTitles {
    public static func assign(_ paths: [String], taken live: Set<String> = []) -> [VaultTitleAssignment] {
        var taken = live
        return paths.sorted().compactMap { path in
            let parts = path.split(separator: "/").map(String.init)
            guard var stem = parts.last else { return nil }
            if stem.lowercased().hasSuffix(".md") { stem.removeLast(3) }
            guard !stem.isEmpty else { return nil }
            let folder = parts.dropLast().joined(separator: "/")
            return VaultTitleAssignment(path: path, title: allocate(stem: stem, folder: folder, taken: &taken))
        }
    }

    private static func allocate(stem: String, folder: String, taken: inout Set<String>) -> String {
        if claim(stem, taken: &taken) { return stem }
        if !folder.isEmpty {
            let suffixed = "\(stem) (\(folder))"
            if claim(suffixed, taken: &taken) { return suffixed }
            return numbered(suffixed, taken: &taken)
        }
        return numbered(stem, taken: &taken)
    }

    private static func numbered(_ base: String, taken: inout Set<String>) -> String {
        var number = 2
        while true {
            let candidate = "\(base) \(number)"
            if claim(candidate, taken: &taken) { return candidate }
            number += 1
        }
    }

    private static func claim(_ title: String, taken: inout Set<String>) -> Bool {
        taken.insert(TitleKey.make(title)).inserted
    }
}
