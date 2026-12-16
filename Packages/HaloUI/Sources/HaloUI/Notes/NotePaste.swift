import AppKit
import HaloNotes
import UniformTypeIdentifiers

/// The pasteboard reads a paste needs; `NSPasteboard` has them, and tests use a fake.
public protocol NotePasteboardReading {
    var types: [NSPasteboard.PasteboardType]? { get }
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data?
    func string(forType dataType: NSPasteboard.PasteboardType) -> String?
}

extension NSPasteboard: NotePasteboardReading {}

/// What a `HaloTextView` needs from the App to read and write pastes (design D8, D12,
/// D19). The App supplies the per-launch proofs, the Keep formatting setting and the
/// attachment handling; HaloUI never touches the store. A proof is a keyed hash under a
/// key the App keeps only in memory, bound to the exact text (and runs) it was made for,
/// so a proof another app copies off the pasteboard fits no other text.
@MainActor public protocol NotePasteboard: AnyObject {
    /// This launch's proof for a copy of `text` with `runs` in Halo's taint-runs type.
    func taintRunsToken(for text: String, runs: [EditorTaintRun]) -> String
    /// Whether `token` is this launch's proof for `text` with `runs`.
    func isTaintRunsToken(_ token: String, for text: String, runs: [EditorTaintRun]) -> Bool
    /// Whether `token`, read from Halo's dictated type, is this launch's dictated proof for `text`.
    func isDictatedToken(_ token: String, for text: String) -> Bool
    /// Settings › Notes › Keep formatting when pasting.
    var keepsFormatting: Bool { get }
    /// Takes the pasteboard's files or image data as attachments and returns true.
    func pasteAttachments(from pasteboard: any NotePasteboardReading, into view: HaloTextView) -> Bool
}

/// The paste order of design D19: Halo's taint runs with a matching token, Halo's
/// dictated text with a matching token, files and images, HTML (converted when Keep
/// formatting is on and the paste keeps style), then plain text. RTF is never read.
/// Everything but the first two is third-party.
public enum NotePaste {
    public static let taintRunsType = NSPasteboard.PasteboardType("io.github.camkeith.halo.taint-runs")
    public static let dictatedType = NSPasteboard.PasteboardType("io.github.camkeith.halo.dictated")
    /// Raw attachment representations in preference order, shared by the editor and the App's reader.
    public static let attachmentFormats:
        [(pasteboardType: NSPasteboard.PasteboardType, mime: String, fileExtension: String)] = [
            (.png, "image/png", "png"),
            (.tiff, "image/tiff", "tiff"),
            (.pdf, "application/pdf", "pdf"),
            (.init(UTType.jpeg.identifier), "image/jpeg", "jpg"),
            (.init(UTType.heic.identifier), "image/heic", "heic"),
            (.init(UTType.gif.identifier), "image/gif", "gif"),
            (.init(UTType.webP.identifier), "image/webp", "webp"),
        ]
    private static let attachmentTypes = attachmentFormats.map(\.pasteboardType)

    /// The types a note editor reads, in the order it prefers them.
    public static let readableTypes: [NSPasteboard.PasteboardType] =
        [taintRunsType, dictatedType, .fileURL]
        + attachmentTypes + [.html, .string]

    public enum Content: Equatable {
        /// Text to insert with its runs (offsets into the text, first-party omitted).
        case text(String, runs: [EditorTaintRun])
        /// Files or image data for the App's attachment handling.
        case attachments
    }

    /// The JSON beside the plain text of a copy from a Halo text view.
    struct TaintPayload: Codable, Equatable {
        var token: String
        var runs: [EditorTaintRun]
    }

    @MainActor public static func read(
        _ pasteboard: any NotePasteboardReading, provider: (any NotePasteboard)?, matchStyle: Bool
    ) -> Content? {
        let types = Set(pasteboard.types ?? [])
        let plain = types.contains(.string) ? pasteboard.string(forType: .string) : nil
        if let provider, let plain {
            if types.contains(taintRunsType), let data = pasteboard.data(forType: taintRunsType),
                let payload = try? JSONDecoder().decode(TaintPayload.self, from: data),
                !payload.token.isEmpty, provider.isTaintRunsToken(payload.token, for: plain, runs: payload.runs)
            {
                return .text(plain, runs: clamped(payload.runs, to: plain.utf16.count))
            }
            if types.contains(dictatedType), let token = pasteboard.string(forType: dictatedType), !token.isEmpty,
                provider.isDictatedToken(token, for: plain)
            {
                return .text(plain, runs: [])
            }
        }
        if provider != nil, types.contains(.fileURL) || !types.isDisjoint(with: attachmentTypes) {
            return .attachments
        }
        if let provider, provider.keepsFormatting, !matchStyle, types.contains(.html),
            let html = pasteboard.string(forType: .html)
        {
            let markdown = HTMLToMarkdown.convert(html)
            if !markdown.isEmpty { return foreign(markdown) }
        }
        if let plain { return foreign(plain) }
        return nil
    }

    /// The taint-runs payload for a copy of `text` with `runs` (relative to the copied text).
    @MainActor static func payload(text: String, runs: [EditorTaintRun], provider: any NotePasteboard) -> Data? {
        try? JSONEncoder().encode(TaintPayload(token: provider.taintRunsToken(for: text, runs: runs), runs: runs))
    }

    /// The bytes a taint-runs proof covers: the text's UTF-8 length, the text, then each run, so no other text and
    /// runs give the same bytes.
    public static func proofInput(text: String, runs: [EditorTaintRun]) -> String {
        "\(text.utf8.count):\(text)" + runs.map { "|\($0.start),\($0.end),\($0.label.rawValue)" }.joined()
    }

    private static func foreign(_ text: String) -> Content {
        let length = text.utf16.count
        return .text(text, runs: length == 0 ? [] : [EditorTaintRun(start: 0, end: length, label: .thirdParty)])
    }

    private static func clamped(_ runs: [EditorTaintRun], to length: Int) -> [EditorTaintRun] {
        runs.compactMap { run in
            let start = max(0, min(run.start, length))
            let end = max(start, min(run.end, length))
            return start < end && run.label != .firstParty
                ? EditorTaintRun(start: start, end: end, label: run.label) : nil
        }
    }
}
