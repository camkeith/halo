import Foundation
import HaloCore

/// What the voice command panel shows (add-voice-commands D6 to D8). Pure, so its words and its keys are tested
/// without a window.
public struct CommandPanelState: Equatable {
    public enum Phase: Equatable, Sendable {
        case waitingForModel, loading, waitingForMemory, paused, waitingForTurn, reading, writing

        public var text: String {
            switch self {
            case .waitingForModel: "Waiting for the language model"
            case .loading: "Loading the model"
            case .waitingForMemory: "Waiting for memory"
            case .paused: "Paused while you dictate"
            case .waitingForTurn: "Waiting for another reply"
            case .reading: "Reading"
            case .writing: "Writing"
            }
        }
    }

    public enum Body: Equatable, Sendable {
        case blocks([CommandBlocks.Block])
        case difference([CommandDiff.Run])
        case sideBySide(original: String, proposed: String)
    }

    public enum Content: Equatable, Sendable {
        case working(Phase, Body)
        case result(Body)
        /// Stopped by the person; nil when nothing was written yet.
        case stopped(Body?)
        /// Not used, because it followed an instruction in text pasted into the note; it can be copied, never inserted.
        case withheld(Body)
        case message(Message)
    }

    /// Why a withheld result is shown but not used.
    public static let withheldText =
        "Halo didn't use this: it follows an instruction in text you pasted. Copy it if you want it, or try again."

    public enum Message: Equatable, Sendable {
        case unchanged, unusable, modelStopped
        case tooMuchText, commandTooLong
        case noModel, modelCheckFailed, stillChecking
        case noMemory
        /// A write command on a main model that does not write new text (`CommandJob.writesAvailable(modelID:)`).
        case writeNeedsLargerModel

        public var text: String {
            switch self {
            case .unchanged: "Halo found nothing to change."
            case .unusable: "Halo couldn't write that. Try again or say it another way."
            case .modelStopped: "The language model stopped. Try again."
            case .tooMuchText: "That's too much text. Select a smaller part."
            case .commandTooLong: "That command is too long. Say it in fewer words."
            case .noModel: "Voice commands need a language model."
            case .modelCheckFailed: "The language model didn't load because its file check failed."
            case .stillChecking: "Halo is still checking the language model. Try again in a moment."
            case .noMemory: "There isn't enough free memory for the language model. Close other apps and try again."
            case .writeNeedsLargerModel: "Writing new text needs Qwen3.5-9B or the 4-bit Qwen4 as the main model."
            }
        }

        /// Running the same words again can help.
        var canRetry: Bool {
            switch self {
            case .unchanged, .unusable, .modelStopped, .stillChecking, .noMemory: true
            case .tooMuchText, .commandTooLong, .noModel, .modelCheckFailed, .writeNeedsLargerModel: false
            }
        }

        var opensSettings: Bool { self == .noModel || self == .modelCheckFailed || self == .writeNeedsLargerModel }
    }

    /// Why an accepted result was not applied. The result stays.
    public enum Refusal: Equatable, Sendable {
        case textChanged, noteUnavailable
        /// Another app (slice 2): the field, the app or the selection is not what the command read.
        case selectionChanged
        /// Another app: the paste did not happen, so nothing changed there.
        case notPasted

        public var text: String {
            switch self {
            case .textChanged: "The text changed. Copy the result or try again."
            case .noteUnavailable: "Halo can't change the note now. Copy the result or go back to the note."
            case .selectionChanged: "The selection changed. Copy the result instead."
            case .notPasted: "Halo couldn't paste the result. Try again or copy it."
            }
        }

        /// Replace could only fail again, so only Copy is left.
        var leavesCopyOnly: Bool { self == .textChanged || self == .selectionChanged }
    }

    public enum Button: Equatable, Sendable {
        case accept, copy, retry, openSettings, discard, stop
    }

    public var instruction: String
    public var kind: CommandJob.Kind
    public var content: Content
    public var warnings: [CommandGuard.Warning]
    public var refusal: Refusal?
    /// The clock beside the phase counts from here.
    public var startedAt: Date?
    /// The result waits for its checks, or is being written into the note.
    public var isBusy: Bool
    public var copied: Bool
    /// The command's words are a text field now, not a line to click.
    public var isEditing: Bool
    /// The source is in a note, not text selected in another app. The checks name it.
    public var inNote: Bool

    public init(
        instruction: String, kind: CommandJob.Kind, content: Content, warnings: [CommandGuard.Warning] = [],
        refusal: Refusal? = nil, startedAt: Date? = nil, isBusy: Bool = false, copied: Bool = false,
        isEditing: Bool = false, inNote: Bool = true
    ) {
        self.instruction = instruction
        self.kind = kind
        self.content = content
        self.warnings = warnings
        self.refusal = refusal
        self.startedAt = startedAt
        self.isBusy = isBusy
        self.copied = copied
        self.isEditing = isEditing
        self.inNote = inNote
    }

    /// In the order they are drawn, the one for Return first. After the text changed, the result can only be copied;
    /// a result that looks like the model declined or followed the note puts Copy first, then Replace or Insert.
    public var buttons: [Button] {
        if refusal?.leavesCopyOnly == true { return shownButtons.filter { $0 != .accept } }
        if isDoubtful, Array(shownButtons.prefix(2)) == [.accept, .copy] {
            return [.copy, .accept] + shownButtons.dropFirst(2)
        }
        return shownButtons
    }

    private var shownButtons: [Button] {
        switch content {
        case .working: [.stop]
        case .result: [.accept, .copy, .retry, .discard]
        case .stopped(nil): [.retry, .discard]
        // Half a rewrite is never wanted.
        case .stopped: kind == .write ? [.accept, .copy, .retry, .discard] : [.copy, .retry, .discard]
        case .withheld: [.copy, .retry, .discard]
        case .message(let message):
            (message.opensSettings ? [.openSettings] : []) + (message.canRetry ? [.retry] : []) + [.discard]
        }
    }

    public func title(_ button: Button) -> String {
        switch button {
        case .accept: kind == .change ? "Replace" : "Insert"
        case .copy: copied ? "Copied" : "Copy"
        case .retry: "Retry"
        case .openSettings: "Open Settings"
        case .discard: "Discard"
        case .stop: "Stop"
        }
    }

    /// The tooltip: the title and the key that presses it. Only the button Return presses names Return.
    public func help(_ button: Button) -> String {
        let title = title(button)
        return switch button {
        case .accept: returnCopies ? title : "\(title) (Return)"
        case .copy: returnCopies ? "\(title) (Return)" : "\(title) (⌘C)"
        case .discard: "\(title) (Esc)"
        case .stop: "\(title) (⌘.)"
        case .retry, .openSettings: title
        }
    }

    /// Return accepts a finished result and nothing else.
    public var canAccept: Bool { buttons.contains(.accept) && !isBusy }

    /// Return copies a result that can no longer be accepted because its text changed, or that looks declined, led by
    /// the note or unmarked by the model.
    public var returnCopies: Bool {
        buttons.first == .copy && (refusal?.leavesCopyOnly == true || isDoubtful || isWithheld)
    }

    private var isWithheld: Bool {
        if case .withheld = content { true } else { false }
    }

    /// The result may not be what the person asked for at all.
    private var isDoubtful: Bool {
        warnings.contains(.declined) || warnings.contains(.followsNote) || warnings.contains(.unmarked)
    }

    /// The button drawn filled: Return's, or the one way on.
    public func isPrimary(_ button: Button) -> Bool {
        switch button {
        case .accept: !returnCopies
        case .openSettings: true
        case .copy: returnCopies
        case .retry, .discard, .stop: false
        }
    }

    /// What VoiceOver says when this replaces `previous`.
    public func announcement(after previous: CommandPanelState?) -> String? {
        if let refusal, refusal != previous?.refusal { return refusal.text }
        guard content != previous?.content else { return nil }
        switch content {
        case .working(let phase, _):
            if case .working(phase, _)? = previous?.content { return nil }
            return phase.text
        case .result:
            return (["Command result ready"] + Self.lines(warnings, kind: kind, inNote: inNote)).joined(separator: ". ")
        case .stopped:
            if case .stopped? = previous?.content { return nil }
            return "Stopped"
        case .withheld: return Self.withheldText
        case .message(let message): return message.text
        }
    }

    // MARK: Warnings

    static let listed = 5

    /// What to check, one line each. `kind` names the button the declined line points at. `inNote` false says
    /// "your text": the source was selected in another app.
    public static func lines(
        _ warnings: [CommandGuard.Warning], kind: CommandJob.Kind = .write, inNote: Bool = true
    ) -> [String] {
        warnings.map { line($0, kind: kind, source: inNote ? "your note" : "your text") }
    }

    private static func line(_ warning: CommandGuard.Warning, kind: CommandJob.Kind, source: String) -> String {
        switch warning {
        case .factsChanged(let values): "Check these changed facts: \(list(values))"
        case .notInSource(let values) where values.count == 1:
            "Check \(values[0]): Halo added it, and it isn't in \(source)."
        case .notInSource(let values):
            "Check \(list(values, and: true)): Halo added them, and they aren't in \(source)."
        case .repeatsSource: "This repeats your note. To change text, select it first."
        case .declined:
            "This looks like the model declined. Check it before you \(kind == .change ? "replace" : "insert")."
        case .followsNote:
            "This may follow an instruction in text you pasted. "
                + "Check it before you \(kind == .change ? "replace" : "insert")."
        case .unmarked:
            "The model did not mark its text. Check where it starts and ends before you "
                + "\(kind == .change ? "replace" : "insert") it."
        case .languageChanged: "The language changed."
        case .longer: "This is much longer than your text."
        case .shorter: "This is much shorter than your text."
        case .instructionLeak: "Words from your command are in the text."
        case .placeholder: "There is a placeholder left to fill in."
        case .greetingOrSignOff: "A greeting or a sign-off was added."
        case .spokenPunctuation: "A spoken punctuation mark is written out."
        }
    }

    /// Five values and a count of the rest. With `and`, the last of up to five values follows "and".
    private static func list(_ values: [String], and: Bool = false) -> String {
        if and, values.count > 1, values.count <= listed {
            return values.dropLast().joined(separator: ", ") + " and " + values[values.count - 1]
        }
        let shown = values.prefix(listed).joined(separator: ", ")
        return values.count > listed ? "\(shown) and \(values.count - listed) more" : shown
    }
}
