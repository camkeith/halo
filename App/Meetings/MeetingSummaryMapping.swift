import Foundation
import HaloCore
import HaloData
import HaloUI

/// Maps a stored summary and the summarizer's state to what the page shows. Pure, so fixtures and tests use it too.
enum MeetingSummaryMapping {
    /// What this Mac can do about a missing or crowded-out model.
    struct Machine {
        var model: MeetingSummaryModel
        /// The models that may write summaries and fit; nil when that is unknown.
        var choices: [ModelSpec]? = nil
        var memoryBytes: UInt64
        var freeBytes: Int64
    }

    static func state(
        record: MeetingSummaryRecord?, activity: MeetingSummarizer.Activity?, failure: MeetingSummarizer.Failure?,
        tooShort: Bool, machine: Machine, speakers: Speakers, defaultTemplate: MeetingSummaryTemplate,
        timeZone: TimeZone = .current, locale: Locale = .autoupdatingCurrent
    ) -> MeetingSummaryViewState {
        let content = record.map { self.content($0, speakers: speakers, timeZone: timeZone, locale: locale) }
        // A summary that waited for a model that may not write it ends by itself.
        let activity = machine.model.isUnsuitable ? nil : activity
        return MeetingSummaryViewState(
            progress: activity.map { progress($0, machine: machine) },
            notice: activity == nil
                ? notice(record: record, failure: failure, tooShort: tooShort, machine: machine) : nil,
            content: content,
            templates: MeetingSummaryTemplate.allCases.map { .init(id: $0.rawValue, title: $0.title) },
            template: record?.template ?? defaultTemplate.rawValue,
            canSummarize: activity == nil && !tooShort && machine.model.mayWrite)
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
        if case .unsuitable(let spec) = machine.model, record != nil || !(tooShort || failure == .tooShort) {
            let reason = unsuitable(spec, machine)
            guard record?.isStale == true else { return reason }
            return .init(
                text: stale, detail: [reason.text, reason.detail].compactMap(\.self).joined(separator: " "),
                button: reason.button)
        }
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
                    text: stale, status: .info,
                    button: machine.model == .missing ? nil : .summarizeAgain)
                : nil
        }
        if tooShort { return Self.tooShort }
        if machine.model == .missing { return missingModel(machine) }
        return .init(text: "This meeting has no summary yet.", button: .summarize)
    }

    private static let tooShort = MeetingSummaryViewState.Notice(
        text: "Too little was said to summarize.", detail: "The transcript has every word.")

    private static let stale = "The transcript or a name changed after this summary was written."
    private static let needsMemory = MeetingSummaryViewState.Notice(
        text: "Meeting summaries need a Mac with more memory.")

    private static func missingModel(_ machine: Machine) -> MeetingSummaryViewState.Notice {
        if machine.choices?.isEmpty == true { return needsMemory }
        return .init(
            text: "Summaries need a language model on this Mac.",
            detail:
                "Download \(names(machine.choices) ?? "one") once. After that, summaries are written here and nothing "
                + "leaves this Mac.",
            button: .openModels)
    }

    private static func unsuitable(_ spec: ModelSpec, _ machine: Machine) -> MeetingSummaryViewState.Notice {
        if machine.choices?.isEmpty == true { return needsMemory }
        let failed = LanguageModelCoordinator.summaryVerdicts[spec.id] == false
        return .init(
            text: modelName(spec.id)
                + (failed
                    ? " isn't accurate enough for meeting summaries."
                    : " hasn't passed Halo's test for meeting summaries."),
            detail: names(machine.choices).map { "Choose \($0) in Settings › Models." }, button: .openModels)
    }

    /// Settings › Meetings, under the switch; nil when the main model writes summaries.
    static func settingsNote(model: MeetingSummaryModel, choices: [ModelSpec]?) -> String? {
        guard !model.mayWrite else { return nil }
        if choices?.isEmpty == true { return "Needs a Mac with more memory." }
        return names(choices).map { "Needs \($0) as the main model in Models." }
            ?? "Needs another main model in Models."
    }

    /// "Qwen3.5-9B or Qwen4-35B-A3B (4-bit)".
    private static func names(_ choices: [ModelSpec]?) -> String? {
        guard let names = choices?.map({ modelName($0.id) }), !names.isEmpty else { return nil }
        return names.joined(separator: " or ")
    }

    // MARK: Lines

    /// Who said a cited block, named as the transcript names that line: a speaker's name or number, "Others" once the
    /// call audio has speakers, the renamed call audio before that, and "Me" or "In the room".
    struct Speakers {
        var speakers: [MeetingSpeakerNames.Speaker] = []
        var callLabel: String? = nil
        var inPerson = false

        func name(_ citation: TranscriptCitation) -> String {
            MeetingSpeakerNames.label(
                speakerID: citation.speakerID, track: citation.track, speakers: speakers, callLabel: callLabel,
                inPerson: inPerson
            ).text
        }
    }

    static func content(
        _ record: MeetingSummaryRecord, speakers: Speakers, timeZone: TimeZone, locale: Locale
    ) -> MeetingSummaryViewState.Content {
        func lines(_ kind: MeetingSummaryLineKind) -> [MeetingSummaryLineState] {
            record.lines.filter { $0.kind == kind }.map { line($0, speakers: speakers) }
        }
        var topics: [MeetingSummaryViewState.Topic] = []
        for stored in record.lines where stored.kind == .topic {
            let heading = stored.heading ?? ""
            let state = line(stored, speakers: speakers)
            if let index = topics.firstIndex(where: { $0.heading == heading }) {
                topics[index].lines.append(state)
            } else {
                topics.append(.init(heading: heading, lines: [state]))
            }
        }
        func actions(suggested: Bool) -> [MeetingActionState] {
            record.lines.filter { $0.kind == .action && ($0.status == .suggested) == suggested }
                .map { action($0, speakers: speakers) }
        }
        return .init(
            overview: lines(.overview), decisions: lines(.decision),
            actions: actions(suggested: false), suggestions: actions(suggested: true),
            topics: topics,
            hallmark: MeetingSummaryViewState.hallmark(
                model: modelName(record.modelID), milliseconds: record.milliseconds, at: record.createdAt,
                timeZone: timeZone, locale: locale))
    }

    static func line(_ line: MeetingSummaryLine, speakers: Speakers) -> MeetingSummaryLineState {
        MeetingSummaryLineState(
            id: line.id, text: line.text, isReworded: line.isReworded,
            anchors: line.citations.map { citation in
                let speaker = speakers.name(citation)
                return MeetingSummaryAnchor(
                    id: citation.blockID, segmentIDs: citation.segmentIDs, startMilliseconds: citation.startMs,
                    quote: citation.quote.map { "\(MeetingSpeakerNames.isolated(speaker)): \($0)" })
            })
    }

    static func action(_ line: MeetingSummaryLine, speakers: Speakers) -> MeetingActionState {
        MeetingActionState(
            line: self.line(line, speakers: speakers),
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
