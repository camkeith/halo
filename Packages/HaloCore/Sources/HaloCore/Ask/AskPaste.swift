import Foundation

/// The long-paste rule (composer spec R2.7, add-ask D10): a paste over 1,000 characters or over 20 lines becomes a
/// Pasted text card instead of filling the field.
public enum AskPaste {
    public static let characterLimit = 1_000
    public static let lineLimit = 20

    public static func isLong(_ text: String) -> Bool {
        text.count > characterLimit || lineCount(text) > lineLimit
    }

    /// Lines as the field shows them; CRLF, CR and LF each end one line.
    public static func lineCount(_ text: String) -> Int {
        text.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
    }

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// The first line with text, trimmed; empty when there is none.
    public static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }
}

/// Attachment limits (D10).
public enum AskAttachmentLimits {
    public static let perMessage = 10
    /// 50 MB, counted in decimal megabytes as Finder shows sizes.
    public static let maxFileBytes: Int64 = 50_000_000
    public static let maxExtractedCharacters = 200_000

    /// How many of `count` offered files attach beside `existing` cards, and the sentence when some are left out.
    public static func accept(count: Int, existing: Int) -> (accepted: Int, message: String?) {
        let accepted = max(0, min(count, perMessage - existing))
        guard accepted < count else { return (accepted, nil) }
        return (accepted, "Attached \(accepted) of \(count) files. Add up to \(perMessage) at a time.")
    }

    public static func tooLargeMessage(name: String) -> String {
        "\(name) is larger than 50 MB."
    }
}
