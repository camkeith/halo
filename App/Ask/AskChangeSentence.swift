import Foundation
import HaloCore
import HaloData
import HaloUI

/// What a change card says (add-agent-tools D14): one sentence with the names the library has now, as something done,
/// something Halo wants to do, or something it wanted to do. It is pure.
struct AskChangeSentence {
    let kind: AskChangeCard.Kind
    let text: String
    /// The names of a change to several items.
    var names: [String] = []

    init(_ record: AskChangeRecord, locale: Locale = .autoupdatingCurrent) {
        let step = record.step
        let details = record.details
        let tool = AgentToolName(rawValue: step.tool)
        let target = Self.target(record)
        names = step.itemCount > 1 ? details.items.compactMap { $0.name.flatMap { $0.isEmpty ? nil : $0 } } : []
        /// The infinitive, "move 2 notes to Projects", and the past, "Moved 2 notes to Projects".
        let wish: String
        let done: String
        switch tool {
        case .createNote:
            kind = .createdNote
            let title = record.title.map { $0.isEmpty ? "Note" : $0 }
            if step.state == .running, title == nil {
                text = "Creating a note"
                return
            }
            wish = "create a note"
            done =
                title.map { "Created \($0)" + (record.folder.map { " in \($0)" } ?? "") }
                ?? "Created a note that was deleted"
        case .editNote:
            kind = .editedNote
            (wish, done) = ("edit \(target)", "Edited \(target)")
        case .rename:
            kind = .renamed
            let old = details.renamedFrom.flatMap { $0.isEmpty ? nil : $0 } ?? target
            if let new = details.renamedTo {
                (wish, done) = ("rename \(old) to \(new)", "Renamed \(old) to \(new)")
            } else {
                (wish, done) = ("rename \(target)", "Renamed \(target)")
            }
        case .moveNotes:
            kind = .moved
            if let folder = details.folder {
                let place = folder.isEmpty ? "a folder that was deleted" : folder
                (wish, done) = ("move \(target) to \(place)", "Moved \(target) to \(place)")
            } else if details.proposal != nil || step.state == .applied {
                let place = step.itemCount > 1 ? "their folders" : "its folder"
                (wish, done) = ("take \(target) out of \(place)", "Took \(target) out of \(place)")
            } else {
                (wish, done) = ("move \(target)", "Moved \(target)")
            }
        case .tagNotes:
            kind = .tagged
            let added = Self.list(details.addedTags.map { "#\($0)" })
            let removed = Self.list(details.removedTags.map { "#\($0)" })
            switch (added.isEmpty, removed.isEmpty) {
            case (false, true): (wish, done) = ("tag \(target) with \(added)", "Tagged \(target) with \(added)")
            case (true, false):
                (wish, done) = ("remove \(removed) from \(target)", "Removed \(removed) from \(target)")
            case (false, false):
                (wish, done) = (
                    "tag \(target) with \(added) and remove \(removed)",
                    "Tagged \(target) with \(added) and removed \(removed)"
                )
            case (true, true): (wish, done) = ("change the tags of \(target)", "Changed the tags of \(target)")
            }
        case .moveToTrash:
            kind = .trashed
            (wish, done) = ("move \(target) to Trash", "Moved \(target) to Trash")
        case .changeActionItem:
            kind = .actionItem
            (wish, done) = Self.actionItem(target, details.action, locale: locale)
        case .savePerson:
            kind = details.isCompany ? .company : .person
            let name =
                (details.person ?? "a person") + (details.otherName.map { ", also called \($0)" } ?? "")
                + (details.company.map { (details.otherName == nil ? "" : ",") + " at \($0)" } ?? "")
            (wish, done) = ("add \(name) to People", "Added \(name)")
        case .saveWord:
            if let trigger = details.snippet {
                kind = .snippet
                (wish, done) = ("add the snippet \(trigger)", "Added the snippet \(trigger)")
            } else {
                kind = .word
                let word = details.word ?? "a word"
                let heard = details.heardAs.map { ", heard as \($0)" } ?? ""
                (wish, done) = ("add \(word) to your dictionary\(heard)", "Added \(word) to your dictionary\(heard)")
            }
        default:
            kind = .addedToNote
            let title = record.title.map { $0.isEmpty ? "Note" : $0 }
            if step.state == .running, title == nil {
                text = "Adding to a note"
                return
            }
            (wish, done) = (
                "add to a note", title.map { "Added to \($0)" } ?? "Added to a note that was deleted"
            )
        }
        switch step.state {
        case .proposed: text = "Halo wants to \(wish)"
        case .declined, .failed: text = "Halo wanted to \(wish)"
        // Nothing is said to be done before it is: a card that runs still says what Halo wants.
        case .running where details.proposal != nil: text = "Halo wants to \(wish)"
        case .running where tool != .createNote && tool != .addToNote: text = "Changing your library"
        case .running, .applied, .read: text = done
        }
    }

    /// What the change is made to: a name for one item, the count for several.
    private static func target(_ record: AskChangeRecord) -> String {
        let items = record.details.items
        let kinds = Set(items.map(\.kind))
        guard record.step.itemCount <= 1 else {
            let noun =
                switch kinds.count == 1 ? kinds.first : nil {
                case "note"?: "notes"
                case "meeting"?: "meetings"
                case "dictation"?: "dictations"
                case "chat"?: "chats"
                default: "items"
                }
            return "\(record.step.itemCount) \(noun)"
        }
        let kind = items.first?.kind ?? record.step.itemKind ?? "note"
        let name = items.first?.name ?? record.title
        switch kind {
        case "dictation": return name.map { $0.isEmpty ? "a dictation" : "the dictation \($0)" } ?? "a dictation"
        case "chat": return name.map { $0.isEmpty ? "a chat" : "the chat \($0)" } ?? "a chat"
        case "folder": return name.map { "the folder \($0)" } ?? "a folder that was deleted"
        case "meeting": return name.map { $0.isEmpty ? "a meeting" : $0 } ?? "a meeting that was deleted"
        case "action": return name ?? "an action item that was deleted"
        default: return name.map { $0.isEmpty ? "Note" : $0 } ?? "a note that was deleted"
        }
    }

    private static func actionItem(
        _ target: String, _ fields: AgentChange.ActionFields?, locale: Locale
    ) -> (wish: String, done: String) {
        guard let fields else { return ("change an action item", "Changed an action item") }
        var parts: [String] = []
        if let owner = fields.owner { parts.append(owner.isEmpty ? "no owner" : "owner \(owner)") }
        if let day = fields.dueDay {
            let date = MeetingActionState.date(day)?.formatted(
                Date.FormatStyle(locale: locale).weekday(.abbreviated).month(.abbreviated).day())
            parts.append(day.isEmpty ? "no due date" : "due \(date ?? day)")
        }
        let rest = parts.isEmpty ? "" : ": " + list(parts)
        // A new text is named even beside a status: a card that waits shows it only in its Changes.
        let hasNewText = fields.text != nil
        let what = hasNewText ? "the text of \(target)" : target
        guard let status = fields.status.flatMap(ActionItemStatus.init(rawValue:)) else {
            return ("change \(what)\(rest)", "Changed \(what)\(rest)")
        }
        let isDismissed = status == .dismissed
        let (mark, marked) = isDismissed ? ("dismiss", "dismissed") : ("mark", "marked")
        let end = (isDismissed ? "" : " as \(status.rawValue)") + rest
        guard hasNewText else { return ("\(mark) \(target)\(end)", "\(marked.capitalized) \(target)\(end)") }
        return ("change \(what) and \(mark) it\(end)", "Changed \(what) and \(marked) it\(end)")
    }

    private static func list(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }
}
