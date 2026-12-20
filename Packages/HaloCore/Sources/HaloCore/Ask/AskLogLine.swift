import Foundation

/// Every Ask log line, built from integers and codes only (add-ask D20). No builder takes a question, answer, title,
/// passage, excerpt, attachment name or content, file id, or a length of any of them.
public enum AskLogLine {
    /// Why a run failed.
    public enum FailureReason: String, Sendable, CaseIterable {
        case serviceQuit, notEnoughMemory, modelCheckFailed, modelCheckRunning, noModel, tooLong, libraryUnavailable,
            other
    }

    /// The kind of file an attachment was read as.
    public enum AttachmentKind: String, Sendable, CaseIterable {
        case text, markdown, rtf, pdf, image, code, pasted, other
    }

    /// A run ended. `model` is a model id; anything that does not look like one is logged as `other`.
    public static func run(
        state: AskReplyState, passages: Int, items: Int, firstTokenMilliseconds: Int?, milliseconds: Int,
        model: String?
    ) -> String {
        let ttft = firstTokenMilliseconds.map(String.init) ?? "none"
        return "ask run state=\(state.rawValue) passages=\(passages) items=\(items) ttftMs=\(ttft) "
            + "ms=\(milliseconds) model=\(modelCode(model))"
    }

    public static func queue(running: Int, waiting: Int) -> String {
        "ask queue running=\(running) waiting=\(waiting)"
    }

    public static func failed(_ reason: FailureReason) -> String {
        "ask failed reason=\(reason.rawValue)"
    }

    public static func attach(kind: AttachmentKind, ok: Bool) -> String {
        "ask attach kind=\(kind.rawValue) ok=\(ok ? 1 : 0)"
    }

    public static func retention(chats: Int) -> String {
        "ask retention chats=\(chats)"
    }

    public static func attachmentsSwept(_ count: Int) -> String {
        "ask attachments swept=\(count)"
    }

    /// A model id such as `mlx-community/Qwen3.5-9B-4bit`: letters, digits, `.`, `_`, `-` and one `/`, no spaces,
    /// with at least one digit (every pinned model id has one). Anything else becomes `other`, so a title passed by
    /// mistake never reaches the log.
    static func modelCode(_ model: String?) -> String {
        guard let model, !model.isEmpty else { return "none" }
        let allowed = model.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-/".contains($0)) }
        guard allowed, model.contains(where: \.isNumber), model.filter({ $0 == "/" }).count <= 1, model.count <= 120
        else { return "other" }
        return model
    }
}
