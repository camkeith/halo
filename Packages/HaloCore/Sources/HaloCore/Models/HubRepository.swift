import Foundation

/// Hugging Face repository names, and the names Halo prints for a model it added (add-model-browser D3).
///
/// An added model's id is `publisher/model@<40-hex commit>`, so a check, a speed and the service's loaded model can
/// never be confused with another revision of the same repository. Nothing here makes a network request.
public enum HubRepository {
    /// The longest a publisher or a model name may be, in bytes, as Hugging Face allows.
    static let componentLimit = 96

    /// True for exactly `publisher/model` with the characters Hugging Face allows in both parts.
    public static func isValid(_ repository: String) -> Bool {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy(isValidComponent)
    }

    /// The `publisher/model` a person typed or pasted, or nil when it is not one.
    ///
    /// Spaces around it are trimmed, and a pasted `https://huggingface.co/publisher/model` link is accepted, with or
    /// without its `https://`; a trailing `/tree/<ref>`, `/blob/<ref>/<path>` or slash, and any query or fragment, are
    /// dropped. A link to another host is not a repository.
    public static func parse(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isBareLink = trimmed.lowercased().hasPrefix("huggingface.co/")
        guard isBareLink || trimmed.contains("://") else { return isValid(trimmed) ? trimmed : nil }
        guard let parts = URLComponents(string: isBareLink ? "https://\(trimmed)" : trimmed),
            let host = parts.host?.lowercased(),
            parts.scheme?.lowercased() == "https" || parts.scheme?.lowercased() == "http",
            host == "huggingface.co", parts.user == nil, parts.password == nil
        else { return nil }
        let segments = parts.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count >= 2 else { return nil }
        let repository = "\(segments[0])/\(segments[1])"
        return isValid(repository) ? repository : nil
    }

    /// The model's own name from an id, without its publisher and without its commit: `Example-9B-4bit` from
    /// `example-labs/Example-9B-4bit@<commit>`. An id Halo no longer holds still has a name.
    public static func name(ofModelID id: ModelSpec.ID) -> String {
        let withoutCommit = id.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard let slash = withoutCommit.lastIndex(of: "/") else { return String(withoutCommit) }
        return String(withoutCommit[withoutCommit.index(after: slash)...])
    }

    /// `publisher/model@<commit>`, the id of a model someone added (D3).
    public static func modelID(repository: String, revision: String) -> ModelSpec.ID {
        "\(repository)@\(revision)"
    }

    /// The repository part of an added model's id, which is the whole id for one of Halo's own models.
    public static func repository(ofModelID id: ModelSpec.ID) -> String {
        String(id.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)[0])
    }

    /// True for a lowercase hex string of exactly `length` characters; a commit is 40.
    public static func isLowerHex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func isValidComponent(_ part: Substring) -> Bool {
        let bytes = part.utf8
        func alphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        guard let first = bytes.first, let last = bytes.last, bytes.count <= componentLimit,
            alphanumeric(first) || first == 95, alphanumeric(last) || last == 95,
            !part.contains(".."), !part.contains("--")
        else { return false }
        return bytes.allSatisfy { alphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }
}
