import Foundation
import HaloData
import HaloUI

/// Every sentence the Memory section, its page and its questions say about a memory (add-agent-memory D6, D7).
nonisolated struct MemoryWords {
    var now = Date()
    var locale = Locale.autoupdatingCurrent
    var timeZone = TimeZone.current

    /// "November 12", with the year when it is not this one.
    func day(_ date: MemoryDate) -> String {
        let thisYear = MemoryDate.day(of: now, in: timeZone).prefix(4)
        return AskMemory.said(date, locale, omitsYear: date.precision != .year && date.day.prefix(4) == thisYear)
    }

    func day(_ date: Date) -> String { day(MemoryDate(date, in: timeZone)) }

    /// "You told Halo, November 12. True since March 2024."
    func line(_ version: MemoryVersion) -> String {
        let (who, learned) = AskMemory.origin(of: version)
        // Nobody said when, so the day it was told says it all.
        let isTold = version.until == nil && version.from.precision == .by && version.from.day == learned.day
        return "\(who), \(day(learned))." + (isTold ? "" : " \(dates(version))")
    }

    /// "True since March 2024.", as the prompt says it.
    func dates(_ version: MemoryVersion) -> String {
        let dates = AskMemory.dates(of: version, day: day)
        return dates.prefix(1).uppercased() + dates.dropFirst() + "."
    }

    /// An earlier version on the page. Only a corrected one was never true.
    func earlier(_ version: MemoryVersion) -> String {
        version.expiredAt.map { "Corrected on \(day($0))." } ?? dates(version)
    }

    static func noun(_ kind: MemorySource.Kind, _ count: Int = 1) -> String {
        let noun =
            switch kind {
            case .note: "note"
            case .meeting: "call"
            case .dictation: "dictation"
            case .ask: "chat"
            case .typed, .kept: "source"
            }
        return count == 1 ? noun : noun + "s"
    }

    /// "1 note and 1 call"
    static func count(_ kinds: [MemorySource.Kind]) -> String {
        [MemorySource.Kind.ask, .note, .meeting, .dictation].compactMap { kind in
            let count = kinds.count { $0 == kind }
            return count == 0 ? nil : "\(count.formatted()) \(noun(kind, count))"
        }.formatted(.list(type: .and))
    }

    /// What is special about a memory now: why no answer reads it, or that its note says something else.
    static func note(_ version: MemoryVersion, changedNotes: Set<String>) -> String? {
        if !version.isUsable {
            let items = version.sources.filter { $0.id != nil && !$0.isMissing }
            return items.count == 1
                ? "Its \(noun(items[0].kind)) is in Trash, so Ask does not use it."
                : "Everything it came from is in Trash, so Ask does not use it."
        }
        return changedNotes.contains(version.id) ? "The note has changed since." : nil
    }

    /// What would take the memory with it, for Keep. Nil for the owner's own words and for a kept one.
    static func goesWith(_ version: MemoryVersion) -> String? {
        let items = version.sources.filter { $0.id != nil && !$0.isMissing }
        guard version.made == .taken, let first = items.first, !version.sources.contains(where: { $0.kind == .kept })
        else { return nil }
        return items.count > 1
            ? "Halo forgets this when you delete all of these."
            : first.isInTrash
                ? "Halo forgets this when Trash erases its \(noun(first.kind))."
                : "Halo forgets this when you delete this \(noun(first.kind))."
    }

    /// "2 memories came only from this call, and 3 answers used them." Nil when nothing goes.
    static func loss(_ loss: MemoryLoss, from items: String) -> String? {
        let count = Set(loss.memories.map(\.memoryID)).count
        guard count > 0 else { return nil }
        let answers =
            switch loss.answers {
            case 0: ""
            case 1: ", and 1 answer used \(count == 1 ? "it" : "them")"
            default: ", and \(loss.answers.formatted()) answers used \(count == 1 ? "it" : "them")"
            }
        return "\(memories(count)) came only from \(items)\(answers)."
    }

    /// "12 earlier versions of 1 note, with everything else in them and 2 pictures that only they show."
    static func ownEarlier(
        _ places: [(kind: MemorySource.Kind, text: MemoryForgetQuestion.Earlier)],
        _ attachments: [MemoryForgetQuestion.Attachment]
    ) -> String {
        func items(_ holds: (MemoryForgetQuestion.Earlier) -> Bool) -> String? {
            let kinds = places.filter { holds($0.text) }.map(\.kind)
            return kinds.isEmpty ? nil : count(kinds)
        }
        let versions = places.reduce(0) { $0 + $1.text.versions.count }
        let lines = places.reduce(0) { $0 + $1.text.lineCount }
        let hidden = places.count { $0.text.hiddenCallLabel }
        let parts = [
            items { !$0.versions.isEmpty }.map {
                "\(versions == 1 ? "1 earlier version" : "\(versions.formatted()) earlier versions") of \($0)"
            },
            items(\.hasTranscript).map { "what \($0) said before you transcribed again" },
            items { !$0.titles.isEmpty }.map { "old titles of \($0)" },
            items { !$0.speakerNames.isEmpty }.map { "old speaker names in \($0)" },
            // The hidden call audio name is the meeting's current name, which nobody sees, not an old one.
            items(\.hiddenCallLabel).map { "the hidden call audio name\(hidden == 1 ? "" : "s") of \($0)" },
            items { $0.lineCount > 0 }.map {
                "the old wording of \(lines == 1 ? "1 line" : "\(lines.formatted()) lines") you changed in the summary of \($0)"
            },
        ].compactMap(\.self)
        // Old titles and several calls are more than one thing.
        let transcripts = places.count { $0.text.hasTranscript }
        let isOne = parts.count == 1 && versions + lines + transcripts == 1
        let shown = [(true, "picture"), (false, "file")].compactMap { isPicture, noun -> String? in
            let count = attachments.count { $0.isPicture == isPicture }
            return count == 0 ? nil : "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
        }
        let pictures =
            shown.isEmpty
            ? "" : " and \(shown.formatted(.list(type: .and))) that only \(isOne ? "it shows" : "they show")"
        let all = parts.formatted(.list(type: .and))
        return
            "\(all.prefix(1).uppercased())\(all.dropFirst()), with everything else in \(isOne ? "it" : "them")\(pictures)."
    }

    /// "The 2 whole messages where you said it, with every edit, in every copy of their chats." A title can also
    /// go when every message went with an earlier Forget. Nil when nothing goes.
    static func messages(_ messages: MemoryForgetQuestion.Messages, isAll: Bool) -> String? {
        let isOne = messages.count == 1
        var said: [String] = []
        if messages.count > 0 {
            said.append(
                "The \(isOne ? "whole message" : "\(messages.count.formatted()) whole messages") where you said "
                    + "\(isAll ? "these" : "it")\(messages.haveEdits ? ", with every edit" : ""), in every copy of "
                    + "\(isOne ? "the chat" : "their chats").")
        }
        if messages.retitledChats > 0 {
            said.append(
                messages.retitledChats == 1
                    ? "A chat title that says \(isAll ? "one of them" : "it") becomes a date."
                    : "\(messages.retitledChats.formatted()) chat titles that say \(isAll ? "one of them" : "it") become dates."
            )
        }
        if messages.chatsWithOldTitles > 0 {
            // Never "that chat": it can be a copy, or another chat than the one with the title above.
            said.append(
                "The old titles of \(messages.chatsWithOldTitles == 1 ? "1 chat" : "\(messages.chatsWithOldTitles.formatted()) chats") go too."
            )
        }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// "2 old lines that Halo wrote, and its first sentence of 1 line you changed, in the summary of 1 call."
    static func haloEarlier(_ places: [MemoryForgetQuestion.Earlier]) -> String {
        let removed = places.reduce(0) { $0 + $1.removedLineCount }
        let changed = places.reduce(0) { $0 + $1.lineCount } - removed
        let old = removed == 1 ? "1 old line that Halo wrote" : "\(removed.formatted()) old lines that Halo wrote"
        let first = changed == 1 ? "first sentence of 1 line" : "first sentences of \(changed.formatted()) lines"
        let what =
            changed == 0
            ? old : removed == 0 ? "Halo’s \(first) you changed" : "\(old), and its \(first) you changed,"
        return "\(what) in the \(places.count == 1 ? "summary" : "summaries") of "
            + "\(count(places.map { _ in .meeting }))."
    }

    /// "Halo’s copy of the file in that message.", and "Your own file stays." Pasted text can be nowhere else.
    static func files(_ files: Int, pasted: Int, in messages: String, areOnlyHere: Bool) -> (
        title: String, detail: String
    ) {
        var (what, says): ([String], [String]) = ([], [])
        if files > 0 {
            what.append(
                files == 1 ? "Halo’s copy of the file" : "Halo’s copies of the \(files.formatted()) files")
            says.append(files == 1 ? "Your own file stays." : "Your own files stay.")
        }
        if pasted > 0 {
            what.append("\(files == 0 ? "The" : "the") pasted text")
            says.append("Halo may have the only copy of the pasted text.")
        }
        if !areOnlyHere { says.append("Halo keeps what is also in another message.") }
        return ("\(what.joined(separator: " and ")) in \(messages).", says.joined(separator: " "))
    }

    /// "The file you don’t tick. It stays in its chat."
    static func keptFiles(_ files: Int, pasted: Int) -> String {
        let what = [files == 0 ? nil : files == 1 ? "file" : "files", pasted == 0 ? nil : "pasted text"]
            .compactMap(\.self).joined(separator: " and ")
        return "The \(what) you don’t tick. "
            + (files + min(pasted, 1) == 1 ? "It stays in its chat." : "They stay in their chat.")
    }

    /// "You named it “First crew”."
    static func named(_ names: [String], of versions: Int) -> String? {
        if versions == 1, let name = names.first { return "You named it “\(name)”." }
        return names.isEmpty
            ? nil
            : "You named \(names.count.formatted()) of them: \(names.map { "“\($0)”" }.formatted(.list(type: .and)))."
    }

    static func memories(_ count: Int) -> String { count == 1 ? "1 memory" : "\(count.formatted()) memories" }
    static func answers(_ count: Int) -> String { count == 1 ? "1 answer" : "\(count.formatted()) answers" }
}

extension MemoryKind {
    nonisolated var title: AskMemoryCard.Kind { self == .fact ? .fact : .howHaloAnswers }
}

extension AskMemoryCard.Kind {
    nonisolated var memoryKind: MemoryKind { self == .fact ? .fact : .preference }
}
