import Darwin
import Foundation
import UniformTypeIdentifiers

nonisolated enum VaultPathError: Error, Equatable {
    case invalidPath, protectedStorage, unavailable, unsupportedObject, unsupportedFilesystem, unsupportedReplacement,
        io
}

nonisolated enum VaultPathPolicy {
    static let componentLimit = 255

    static func components(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(isInputComponent) else { throw VaultPathError.invalidPath }
        return parts
    }

    static func isInputComponent(_ name: String) -> Bool {
        let folded = key(name)
        return !name.isEmpty && name.utf8.count <= componentLimit
            && !folded.hasPrefix(".") && !isGitAlias(folded)
            && !folded.contains("/") && !folded.contains("\\") && !folded.contains(":")
            && !name.unicodeScalars.contains {
                $0.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains($0)
            }
    }

    static func isPackage(_ name: String) -> Bool {
        let ext = (key(name) as NSString).pathExtension
        if ["app", "bundle", "framework", "plugin", "xcodeproj", "xcworkspace"].contains(ext) { return true }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .package) || type.conforms(to: .bundle)
    }

    static func key(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    static func isGitAlias(_ folded: String) -> Bool {
        // Reject the reserved short name with or without an extension.
        folded.split(separator: ".", maxSplits: 1).first == "git~1"
    }
}

/// Allocate in stable caller order, once per parent, with folders and files sharing the same namespace.
nonisolated struct VaultNameAllocator {
    private var occupied: Set<String> = []

    static func isPortable(_ name: String) -> Bool {
        let folded = VaultPathPolicy.key(name)
        guard VaultPathPolicy.isInputComponent(name), !VaultPathPolicy.isPackage(name),
            !folded.hasPrefix("halo-vault-"), !folded.hasSuffix("."), !folded.hasSuffix(" "),
            !folded.contains(where: { "<>\"|?*".contains($0) })
        else { return false }
        let stem = folded.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces)
        if ["con", "prn", "aux", "nul", "conin$", "conout$"].contains(stem) { return false }
        return
            !((stem.hasPrefix("com") || stem.hasPrefix("lpt")) && stem.count == 4
            && stem.last?.isASCII == true && stem.last?.isNumber == true)
    }

    mutating func allocate(_ proposed: String, id: UUID) -> String {
        if Self.isPortable(proposed), occupied.insert(VaultPathPolicy.key(proposed)).inserted {
            return proposed
        }
        let ext = (proposed as NSString).pathExtension
        let suffix =
            !ext.isEmpty && ext.utf8.count <= 16 && !VaultPathPolicy.isPackage(proposed)
                && ext.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
            ? ".\(ext)" : ""
        let stem = suffix.isEmpty ? proposed : (proposed as NSString).deletingPathExtension
        let visibleStem = String(
            String.UnicodeScalarView(stem.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
        let readable = VaultPathPolicy.key(visibleStem).map { character in
            character.isLetter || character.isNumber || character == " " || character == "-" ? character : "-"
        }
        let base = "item-" + String(readable).trimmingCharacters(in: .whitespacesAndNewlines)
        let idSuffix = "-" + id.uuidString.lowercased()
        var index = 0
        while true {
            let tail = idSuffix + (index == 0 ? "" : "-\(index)") + suffix
            let budget = VaultPathPolicy.componentLimit - tail.utf8.count
            var prefix = ""
            for character in base {
                if prefix.utf8.count + String(character).utf8.count > budget { break }
                prefix.append(character)
            }
            let name = prefix + tail
            if Self.isPortable(name), occupied.insert(VaultPathPolicy.key(name)).inserted { return name }
            index += 1
        }
    }
}
