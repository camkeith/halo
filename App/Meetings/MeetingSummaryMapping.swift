import Foundation
import HaloCore
import HaloData
import HaloUI

/// Maps a stored summary and the summarizer's state to what the page shows. Pure, so fixtures and tests use it too.
enum MeetingSummaryMapping {
    /// What this Mac can do about a missing or crowded-out model.
    struct Machine {
        var model: MeetingSummaryModel
        var memoryBytes: UInt64
        var freeBytes: Int64
    }

    static func state(
        record: MeetingSummaryRecord?, activity: MeetingSummarizer.Activity?, failure: MeetingSummarizer.Failure?,
        tooShort: Bool, machine: Machine, othersName: String, defaultTemplate: MeetingSummaryTemplate,
        timeZone: TimeZone = .current, locale: Locale = .autoupdatingCurrent
    ) -> MeetingSummaryViewState {
        let content = record.map { self.content($0, othersName: othersName, timeZone: timeZone, locale: locale) }
        return MeetingSummaryViewState(
            progress: activity.map { progress($0, machine: machine) },
            notice: activity == nil
                ? notice(record: record, failure: failure, tooShort: tooShort, machine: machine) : nil,
            content: content,
            templates: MeetingSummaryTemplate.allCases.map { .init(id: $0.rawValue, title: $0.title) },
            template: record?.template ?? defaultTemplate.rawValue,
            canSummarize: activity == nil && !tooShort && machine.model != .missing)
    }

    static func progress(_ activity: MeetingSummarizer.Activity, machine: Machine) -> MeetingSummaryViewState.Progress {
        switch activity {
        case .queued:
            .init(text: "Waiting to write the summary", detail: "Halo starts when its other work on this Mac is done.")
        case .waitingForModel:
            .init(
                text: "Waiting for the language model",
                detail: "Halo writes the summary once the download is finished and checked.")
        case .loading: .init(text: "Getting the language model ready")
        case .waitingForMemory:
            .init(text: "Waiting for free memory", detail: memoryAdvice(machine))
        case .pausedForDictation: .init(text: "Paused while you dictate")
        case .writing(let part, let parts):
            .init(
                text: "Writing summary", detail: parts > 1 ? "Part \(part) of \(parts)" : nil, isWriting: true)
        }
    }

    private static func memoryAdvice(_ machine: Machine) -> String {
        guard isSmall(machine) else { return "Close other apps and Halo goes on by itself." }
        let sentence = EightGigabyteVerdict.sentence(freeBytes: machine.freeBytes)
        return sentence == EightGigabyteVerdict.runsNow
            ? "Close other apps and Halo goes on by itself." : "\(sentence) Halo goes on by itself."
    }

    private static func isSmall(_ machine: Machine) -> Bool {
        machine.memoryBytes < 16 * HardwareModelTiers.gibibyte
    }

    private static func notice(
        record: MeetingSummaryRecord?, failure: MeetingSummarizer.Failure?, tooShort: Bool, machine: Machine
    ) -> MeetingSummaryViewState.Notice? {
        let untouched =
            record == nil ? "The transcript is untouched." : "Your earlier summary and the transcript are untouched."
        switch failure {
        case .noModel: return missingModel(machine)
        case .tooShort: return Self.tooShort
        case .unreadable, .unsupported:
            return .init(
                text: "Halo couldn't write a summary that the transcript backs up.", detail: untouched,
                status: .attention, button: .tryAgain)
        case .interrupted:
            return .init(
                text: "Halo closed unexpectedly while it wrote this summary.", detail: untouched,
                status: .attention, button: .tryAgain)
        case .modelFailed:
            return .init(
                text: "The language model stopped before the summary was finished.", detail: untouched,
                status: .attention, button: .tryAgain)
        case .storage:
            return .init(
                text: "Halo couldn't save the summary.", detail: untouched, status: .attention, button: .tryAgain)
        case nil: break
        }
        if let record {
            return record.isStale
                ? .init(
                    text: "The transcript or a name changed after this summary was written.", status: .info,
                    button: machine.model == .missing ? nil : .summarizeAgain)
                : nil
        }
        if tooShort { return Self.tooShort }
        if machine.model == .missing { return missingModel(machine) }
        return .init(text: "This meeting has no summary yet.", button: .summarize)
    }

    private static let tooShort = MeetingSummaryViewState.Notice(
        text: "Too little was said to summarize.", detail: "The transcript has every word.")

    private static func missingModel(_ machine: Machine) -> MeetingSummaryViewState.Notice {
        .init(
            text: "Summaries need a language model on this Mac.",
            detail: isSmall(machine)
                ? "This Mac has 8 GB of memory, so a summary needs about 5 GB of it free. Halo writes it after the "
                    + "call, when other apps leave room."
                : "Download one once. After that, summaries are written here and nothing leaves this Mac.",
            button: .openModels)
    }

    // MARK: Lines

    static func content(
        _ record: MeetingSummaryRecord, othersName: String, timeZone: TimeZone, locale: Locale
    ) -> MeetingSummaryViewState.Content {
        func lines(_ kind: MeetingSummaryLineKind) -> [MeetingSummaryLineState] {
            record.lines.filter { $0.kind == kind }.map { line($0, othersName: othersName) }
        }
        var topics: [MeetingSummaryViewState.Topic] = []
        for stored in record.lines where stored.kind == .topic {
            let heading = stored.heading ?? ""
            let state = line(stored, othersName: othersName)
            if let index = topics.firstIndex(where: { $0.heading == heading }) {
                topics[index].lines.append(state)
            } else {
                topics.append(.init(heading: heading, lines: [state]))
            }
        }
        func actions(suggested: Bool) -> [MeetingActionState] {
            record.lines.filter { $0.kind == .action && ($0.status == .suggested) == suggested }
                .map { action($0, othersName: othersName) }
        }
        return .init(
            overview: lines(.overview), decisions: lines(.decision),
            actions: actions(suggested: false), suggestions: actions(suggested: true),
            topics: topics,
            hallmark: MeetingSummaryViewState.hallmark(
                model: modelName(record.modelID), milliseconds: record.milliseconds, at: record.createdAt,
                timeZone: timeZone, locale: locale))
    }

    static func line(_ line: MeetingSummaryLine, othersName: String) -> MeetingSummaryLineState {
        MeetingSummaryLineState(
            id: line.id, text: line.text, isReworded: line.isReworded,
            anchors: line.citations.map { citation in
                let speaker = citation.track == .me ? MeetingViewState.meLabel : othersName
                return MeetingSummaryAnchor(
                    id: citation.blockID, segmentIDs: citation.segmentIDs, startMilliseconds: citation.startMs,
                    quote: citation.quote.map { "\(speaker): \($0)" })
            })
    }

    static func action(_ line: MeetingSummaryLine, othersName: String) -> MeetingActionState {
        MeetingActionState(
            line: self.line(line, othersName: othersName),
            status: line.status.flatMap { MeetingActionStatus(rawValue: $0.rawValue) } ?? .open, owner: line.owner,
            duePhrase: line.duePhrase, dueDay: line.dueDay)
    }

    /// The model without its conversion: "mlx-community/Qwen3.5-9B-4bit" reads "Qwen3.5-9B". The two Qwen4
    /// builds keep their bits, as everywhere else.
    static func modelName(_ id: String) -> String {
        let qwen4 = [ModelRegistry.qwen4_35BA3B3bit, ModelRegistry.qwen4_35BA3B]
        if let build = qwen4.first(where: { $0.id == id }) { return build.displayName }
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return name.replacing(/(-(mlx|MLX))?-[0-9]bit.*/, with: "")
    }
}
