import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import PDFKit
import Testing

@testable import Halo

@Suite @MainActor struct MeetingSummarizerTests {
    private static let date = Date(timeIntervalSince1970: 1_766_000_000)
    static let turns: [(track: MeetingTrack, text: String)] = [
        (.others, "We agreed to launch the new site in March because the contract is late this year."),
        (.me, "Fine, I will send the budget to the whole team before we talk again next week."),
        (.others, "Good, then marketing waits for the numbers and we look at the plan after that."),
        (.me, "That works for me, and I think we covered everything we wanted to cover today."),
    ]
    static let reply = """
        {"kind":"overview","text":"The launch moves to March.","refs":[1]}
        {"kind":"decision","text":"Launch the new site in March.","refs":[1]}
        {"kind":"action","text":"Send the budget to the team","owner":"Me","due":null,"refs":[2]}
        {"kind":"action","text":"Hire a designer","owner":"Jon","due":"Friday","refs":[2]}
        {"kind":"topic","heading":"Marketing","text":"Marketing waits for the numbers.","refs":[3]}
        """

    @Observable @MainActor final class Recording { var on = false }

    @MainActor private final class Rig {
        let temporary: TemporaryStore
        let service: FakeSummaryService
        let settings: MeetingSettings
        let defaults: UserDefaults
        var model: MeetingSummaryModel = .ready(ModelRegistry.qwen35_9B)
        let recording: Recording
        private(set) var summarizer: MeetingSummarizer!
        /// Runs at every pause, with its length.
        var paused: @MainActor (Duration) async -> Void = { _ in }

        init(_ steps: [FakeSummaryService.Step], outcomes: [SwitchOutcome] = []) async throws {
            temporary = try await TemporaryStore()
            service = FakeSummaryService(steps, outcomes: outcomes)
            let name = "halo-summary-tests-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: name)!
            defaults.removePersistentDomain(forName: name)
            settings = MeetingSettings(defaults: defaults)
            let recording = Recording()
            self.recording = recording
            summarizer = MeetingSummarizer(
                .init(
                    // A summary that still waits when its test ends finds no model and stops.
                    store: temporary.store, service: service, model: { [weak self] in self?.model ?? .missing },
                    isRecording: { recording.on }, settings: settings, now: { MeetingSummarizerTests.date },
                    sleep: { [weak self] duration in
                        await self?.paused(duration)
                        try Task.checkCancellation()
                    }))
        }

        func meeting(_ turns: [(track: MeetingTrack, text: String)] = MeetingSummarizerTests.turns) async throws
            -> String
        {
            try await temporary.store.finishedMeeting(at: MeetingSummarizerTests.date, turns: turns)
        }
    }

    @Test func theHallmarkNamesTheModelWithoutItsConversion() {
        let names = ModelRegistry.languageModels.map { MeetingSummaryMapping.modelName($0.id) }
        #expect(
            names == [
                "Qwen3.5-4B", "Qwen3.5-9B", "Qwen3.6-35B-A3B", "Qwen4-35B-A3B (3-bit)", "Qwen4-35B-A3B (4-bit)",
            ])
        #expect(Set(ModelRegistry.languageModels.map(\.displayName)).count == names.count)
    }

    @Test func aFinishedMeetingGetsACheckedSummaryByItself() async throws {
        let rig = try await Rig([.phases([.loading(fraction: 0), .prefill, .writing], then: Self.reply)])
        let id = try await rig.meeting()
        await rig.summarizer.transcriptWritten(id)
        #expect(rig.summarizer.activities[id] != nil)
        await rig.summarizer.settle()
        let summary = try #require(try await rig.temporary.store.meetingSummary(meetingID: id))
        #expect(summary.lines.map(\.kind) == [.overview, .decision, .action, .topic])
        #expect(summary.lines.allSatisfy { $0.citations.contains(where: \.isAvailable) })
        // The designer was never mentioned, so that line is dropped.
        #expect(summary.lines.first { $0.kind == .action }?.owner == "Me" && summary.droppedLines == 1)
        #expect(rig.summarizer.activities[id] == nil && rig.summarizer.failures[id] == nil)
        let request = try #require(rig.service.requests.first)
        #expect(request.role == .notes && request.expectedModelID == ModelRegistry.qwen35_9B.id)
        #expect(rig.service.activations.first?.loadNow == false)
        #expect(rig.service.activations.first?.initiator == .background)
    }

    @Test func nothingIsWrittenWithoutAModelOrWhenTurnedOff() async throws {
        let rig = try await Rig([])
        let id = try await rig.meeting()
        rig.settings.summarizeAutomatically = false
        await rig.summarizer.transcriptWritten(id)
        #expect(rig.summarizer.activities.isEmpty)
        rig.settings.summarizeAutomatically = true
        rig.model = .missing
        await rig.summarizer.transcriptWritten(id)
        #expect(rig.summarizer.activities.isEmpty && rig.summarizer.failures.isEmpty)
        rig.summarizer.summarize(id, template: .general)
        #expect(rig.summarizer.failures[id] == .noModel && rig.service.requests.isEmpty)
    }

    /// A main model that did not pass (D35): nothing is queued, sent or called a failure, also not at launch. Once the
    /// person picks one that did, the summary is written.
    @Test func aModelThatDidNotPassWritesNothing() async throws {
        let rig = try await Rig([.reply(Self.reply)])
        let id = try await rig.temporary.store.finishedMeeting(at: MeetingSummarizerTests.date, turns: Self.turns)
        let model = Switch(.unsuitable(ModelRegistry.qwen35_4B))
        let summarizer = MeetingSummarizer(
            .init(
                store: rig.temporary.store, service: rig.service, model: { model.value }, isRecording: { false },
                settings: rig.settings, now: { MeetingSummarizerTests.date }))
        let launch = Task { await summarizer.recover() }
        await summarizer.transcriptWritten(id)
        summarizer.summarize(id, template: .general)
        try await Task.sleep(for: .milliseconds(50))
        #expect(summarizer.activities.isEmpty && summarizer.failures.isEmpty)
        #expect(rig.service.activations.isEmpty && rig.settings.unfinishedSummaries.isEmpty)
        model.value = .ready(ModelRegistry.qwen35_9B)
        await launch.value
        await summarizer.settle()

        // A stored summary stays on the page, whatever the main model is now. Only Summarize Again is off.
        func page(_ record: MeetingSummaryRecord) -> MeetingSummaryViewState {
            MeetingSummaryMapping.state(
                record: record, activity: nil, failure: nil, tooShort: false,
                machine: .init(
                    model: .unsuitable(ModelRegistry.qwen35_4B), choices: [ModelRegistry.qwen35_9B],
                    memoryBytes: 32 << 30, freeBytes: 0), speakers: .init(), defaultTemplate: .general)
        }
        let written = page(try #require(try await rig.temporary.store.meetingSummary(meetingID: id)))
        #expect(written.content?.isEmpty == false && !written.canSummarize)
        #expect(written.notice?.text == "Qwen3.5-4B isn't accurate enough for meeting summaries.")
        _ = try await rig.temporary.store.renameOthersSpeaker(id: id, label: "Jon", at: Date())
        let stale = page(try #require(try await rig.temporary.store.meetingSummary(meetingID: id)))
        #expect(stale.content != nil && stale.notice?.button == .openModels)
        #expect(stale.notice?.text == "The transcript or a name changed after this summary was written.")
        #expect(stale.notice?.detail?.hasPrefix("Qwen3.5-4B isn't accurate enough") == true)
    }

    /// Once the call audio has speakers, its renamed label could stand for just one of them: the transcript reads
    /// "Others" for an unnamed call line, so the summary is written with "Others" and not the old label, and each
    /// citation reads the label its line shows now.
    @Test func aSeparatedCallUsesTheLabelsTheTranscriptShows() async throws {
        let rig = try await Rig([.reply(Self.reply)])
        let store = rig.temporary.store
        let id = try await rig.meeting()
        _ = try await store.renameOthersSpeaker(id: id, label: "Jon", at: Self.date)
        let others = try #require(try await store.meetingSummaryInput(id: id)).segments.filter { $0.track == .others }
        try await store.replaceSegments(
            meetingID: id, track: .others,
            with: others.map { MeetingSegmentDraft(startMs: $0.startMs, endMs: $0.endMs, text: $0.text, speaker: 0) },
            engine: "parakeetUltra", ms: 1)
        rig.summarizer.summarize(id, template: .general)
        await rig.summarizer.settle()
        let prompt = try #require(rig.service.requests.first).messages.map(\.content).joined(separator: "\n")
        #expect(prompt.contains("Others: We agreed") && !prompt.contains("Jon:"))
        let record = try #require(try await store.meetingSummary(meetingID: id))
        func quotes() async throws -> [String] {
            let speakers = MeetingSummaryMapping.Speakers(
                speakers: try await store.meetingSpeakers(id: id).map(MeetingPageModel.speaker), callLabel: "Jon")
            return MeetingSummaryMapping.content(
                record, speakers: speakers, timeZone: .gmt, locale: Locale(identifier: "en_US")
            ).overview.flatMap(\.anchors).compactMap(\.quote)
        }
        #expect(try await quotes().first?.hasPrefix("\u{2068}Others\u{2069}: We agreed") == true)
        let speaker = try #require(try await store.meetingSpeakers(id: id).first?.id)
        try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: "Cameron"], at: Self.date)
        #expect(try await quotes().first?.hasPrefix("\u{2068}Cameron\u{2069}: We agreed") == true)
        // A call that was never separated keeps its renamed label.
        let plain = try await unseparatedQuotes(of: rig.meeting(), renamed: "Jon", rig)
        #expect(plain.first?.hasPrefix("\u{2068}Jon\u{2069}: We agreed") == true)
    }

    /// add-meeting-speakers slice 3: the model reads each line under the name the transcript shows, a promise belongs to
    /// whoever made it, and naming somebody afterwards offers a new summary.
    @Test func aNamedSpeakerReachesTheModelAndOwnsTheirTask() async throws {
        let task = """
            {"kind":"action","text":"Send the budget to the whole team","owner":"Speaker 1","due":null,"refs":[1]}
            """
        let rig = try await Rig([.reply(task), .reply(task)])
        let store = rig.temporary.store
        let id = try await rig.meeting([
            (.others, "Fine, I will send the budget to the whole team before we talk again next week."),
            (.others, "Good, then marketing waits for the numbers and we look at the plan after that."),
            (.me, "That works for me, and I think we covered everything we wanted to cover today."),
        ])
        let lines = try await store.meetingSegments(id: id).filter { $0.track == .others }
        try await store.replaceSegments(
            meetingID: id, track: .others,
            with: zip(lines, [0, 1]).map {
                MeetingSegmentDraft(startMs: $0.startMs, endMs: $0.endMs, text: $0.text, speaker: $1)
            }, engine: "parakeetUltra", ms: 1)
        func summarize() async throws -> MeetingSummaryLine {
            rig.summarizer.summarize(id, template: .general)
            await rig.summarizer.settle()
            return try #require(try await store.meetingSummary(meetingID: id)?.lines.first { $0.kind == .action })
        }
        func prompt() -> String { rig.service.requests.last?.messages.map(\.content).joined(separator: "\n") ?? "" }
        #expect(try await summarize().owner == nil, "Speaker 1 is nobody yet")
        #expect(prompt().contains("[1] Speaker 1: Fine") && prompt().contains("[2] Speaker 2: Good"))
        let speaker = try #require(try await store.meetingSpeakers(id: id).first?.id)
        try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: "Jon"], at: Self.date)
        #expect(try await store.meetingSummary(meetingID: id)?.isStale == true)
        #expect(try await summarize().owner == "Jon")
        #expect(prompt().contains("[1] Jon: Fine") && prompt().contains("[2] Speaker 2: Good"))
    }

    private func unseparatedQuotes(of id: String, renamed label: String, _ rig: Rig) async throws -> [String] {
        let store = rig.temporary.store
        _ = try await store.renameOthersSpeaker(id: id, label: label, at: Self.date)
        let input = try #require(try await store.meetingSummaryInput(id: id))
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: [.init(kind: .overview, text: "The launch moves.", segmentIDs: [input.segments[0].id])]),
            for: input, at: Self.date)
        let record = try #require(try await store.meetingSummary(meetingID: id))
        return MeetingSummaryMapping.content(
            record, speakers: .init(callLabel: label), timeZone: .gmt, locale: Locale(identifier: "en_US")
        ).overview.flatMap(\.anchors).compactMap(\.quote)
    }

    @Observable @MainActor final class Switch {
        var value: MeetingSummaryModel
        init(_ value: MeetingSummaryModel) { self.value = value }
    }

    /// The main model changes to one that did not pass while one meeting waits and another is behind it.
    @Test(arguments: [true, false]) func aWaitingSummaryEndsWhenTheMainModelMayNotWriteIt(
        recording: Bool
    ) async throws {
        let rig = try await Rig([])
        let model = Switch(recording ? .ready(ModelRegistry.qwen35_9B) : .preparing)
        let calls = Recording()
        calls.on = recording
        let summarizer = MeetingSummarizer(
            .init(
                store: rig.temporary.store, service: rig.service, model: { model.value }, isRecording: { calls.on },
                settings: rig.settings))
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        await summarizer.transcriptWritten(first)
        summarizer.summarize(second, template: .general)
        let waiting: MeetingSummarizer.Activity = recording ? .queued : .waitingForModel
        for await activity in Observations({ summarizer.activities[first] }) where activity == waiting { break }
        try await Task.sleep(for: .milliseconds(50))
        #expect(summarizer.activities.count == 2)
        model.value = .unsuitable(ModelRegistry.qwen35_4B)
        for await count in Observations({ summarizer.activities.count }) where count == 0 { break }
        #expect(summarizer.failures.isEmpty && rig.settings.unfinishedSummaries.isEmpty)
        #expect(rig.service.requests.isEmpty)
    }

    @Test func aShortMeetingAndAnUnsupportedReplySayWhy() async throws {
        let rig = try await Rig([.reply(#"{"kind":"overview","text":"Aliens landed in Ohio.","refs":[1]}"#)])
        let short = try await rig.meeting([(.me, "Hello, can you hear me?"), (.others, "Yes, bye.")])
        rig.summarizer.summarize(short, template: .general)
        await rig.summarizer.settle()
        #expect(rig.summarizer.failures[short] == .tooShort && rig.service.requests.isEmpty)
        let made = try await rig.meeting()
        rig.summarizer.summarize(made, template: .general)
        await rig.summarizer.settle()
        #expect(rig.summarizer.failures[made] == .unsupported)
        #expect(try await rig.temporary.store.meetingSummary(meetingID: made) == nil)
    }

    @Test func itWaitsForARecordingAndForMemory() async throws {
        let rig = try await Rig(
            [.reply(Self.reply)], outcomes: [.queued(neededBytes: 5, freeBytes: 1), .selected])
        let id = try await rig.meeting()
        rig.recording.on = true
        rig.summarizer.summarize(id, template: .general)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.service.activations.isEmpty && rig.summarizer.activities[id] == .queued)
        rig.recording.on = false
        await rig.summarizer.settle()
        // Refused for memory, then selected to write and to review the lines. Somebody took every task on.
        #expect(rig.service.activations.count == 3)
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id) != nil)
    }

    nonisolated private static let memoryErrors: [LLMServiceError] = [
        .notEnoughMemory(neededBytes: 5, freeBytes: 1), .loadFailed("memory"),
    ]

    /// The service gives up on a load after 30 s without memory. The summary waits for as long as it takes, then it is
    /// written. Later tries ask the service to load now, which says "queued" at once and blocks nobody in between.
    @Test(arguments: memoryErrors) func aModelThatCannotLoadIsAWaitForMemory(error: LLMServiceError) async throws {
        let short = SwitchOutcome.queued(neededBytes: 5, freeBytes: 1)
        let rig = try await Rig(
            [.error(error), .error(error), .reply(Self.reply)],
            outcomes: [.selected, short, short, short, .refused(error), .ready(loadMilliseconds: 1, beside: false)])
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        var shown: [MeetingSummarizer.Activity?] = []
        var next: [MeetingSummarizer.Activity?] = []
        rig.paused = { _ in
            // The second summary starts when the first is done.
            guard rig.summarizer.activities[first] != nil else { return }
            shown.append(rig.summarizer.activities[first])
            next.append(rig.summarizer.activities[second])
        }
        rig.summarizer.summarize(first, template: .general)
        rig.summarizer.summarize(second, template: .general)
        while rig.summarizer.activities[first] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(rig.summarizer.failures[first] == nil)
        #expect(try await rig.temporary.store.meetingSummary(meetingID: first) != nil)
        #expect(shown == Array(repeating: .waitingForMemory, count: 6))
        #expect(next == Array(repeating: .queued, count: 6))
        let loadNow = rig.service.activations.map(\.loadNow)
        #expect(loadNow.first == false && loadNow.dropFirst().prefix(6).allSatisfy { $0 })
        rig.summarizer.cancel(second)
    }

    @Test func cancellingTheWaitForMemoryLetsTheNextMeetingWait() async throws {
        let short = LLMServiceError.notEnoughMemory(neededBytes: 5, freeBytes: 1)
        let rig = try await Rig([.error(short), .reply(Self.reply)])
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        rig.paused = { _ in try? await Task.sleep(for: .seconds(600)) }
        rig.summarizer.summarize(first, template: .general)
        rig.summarizer.summarize(second, template: .general)
        for await activity in Observations({ rig.summarizer.activities[first] })
        where activity == .waitingForMemory || activity == nil { break }
        #expect(rig.summarizer.activities[second] == .queued)
        rig.summarizer.cancel(first)
        await rig.summarizer.settle()
        #expect(rig.summarizer.activities.isEmpty && rig.summarizer.failures.isEmpty)
        #expect(rig.settings.unfinishedSummaries.isEmpty)
        #expect(try await rig.temporary.store.meetingSummary(meetingID: first) == nil)
        #expect(try await rig.temporary.store.meetingSummary(meetingID: second) != nil)
        // Memory was short a moment ago, so the next one does not make the service wait for it either.
        #expect(rig.service.activations.dropFirst().first?.loadNow == true)
    }

    /// While it waits, the model can be removed or a meeting can start.
    @Test func theWaitForMemoryNoticesARecordingAndAMissingModel() async throws {
        let short = SwitchOutcome.queued(neededBytes: 5, freeBytes: 1)
        let rig = try await Rig([], outcomes: Array(repeating: short, count: 50))
        let id = try await rig.meeting()
        rig.paused = { _ in rig.recording.on = true }
        rig.summarizer.summarize(id, template: .general)
        for await activity in Observations({ rig.summarizer.activities[id] }) where activity == .queued {
            if rig.recording.on { break }
        }
        #expect(rig.service.activations.count == 1)
        rig.paused = { _ in rig.model = .missing }
        rig.recording.on = false
        await rig.summarizer.settle()
        #expect(rig.summarizer.failures[id] == .noModel && rig.service.requests.isEmpty)
    }

    @Test func dictationShowsAsAPauseAndCancelStoresNothing() async throws {
        let rig = try await Rig([.hang(.pausedForDictation)])
        let id = try await rig.meeting()
        rig.summarizer.summarize(id, template: .general)
        for await activity in Observations({ rig.summarizer.activities[id] }) where activity == .pausedForDictation {
            break
        }
        rig.summarizer.cancel(id)
        #expect(await eventually { rig.service.cancels.count == 1 })
        rig.service.endUnheard()
        await rig.summarizer.settle()
        #expect(rig.summarizer.activities.isEmpty && rig.summarizer.failures.isEmpty)
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id) == nil)
        // The service hears it and stops writing (add-voice-commands build note 46).
        #expect(rig.service.cancels.count == 1 && rig.service.cancels == rig.service.requests.map(\.id))
    }

    @Test func aLostServiceIsAskedAgainAndThenReported() async throws {
        let rig = try await Rig([.cancelled, .reply(Self.reply), .cancelled, .cancelled, .cancelled])
        let id = try await rig.meeting()
        rig.summarizer.summarize(id, template: .standup)
        await rig.summarizer.settle()
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id)?.template == "standup")
        rig.summarizer.summarize(id, template: .general)
        await rig.summarizer.settle()
        #expect(rig.summarizer.failures[id] == .modelFailed)
        // The earlier summary stays.
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id)?.template == "standup")
    }

    /// The request for missing line numbers is part of the same part: the progress stays, a lost service is asked again,
    /// and Cancel stores nothing.
    @Test func theRequestForLineNumbersIsLikeTheOthers() async throws {
        let bare = #"{"kind":"topic","heading":"Marketing","text":"Marketing waits for the numbers."}"#
        let full = #"{"kind":"topic","heading":"Marketing","text":"Marketing waits for the numbers.","refs":[3]}"#
        let first = #"{"kind":"overview","text":"The launch moves to March.","refs":[1]}"# + "\n" + bare
        let rig = try await Rig([.reply(first), .cancelled, .reply(full), .reply(first), .hang(.writing)])
        let store = rig.temporary.store
        let id = try await rig.meeting()
        rig.summarizer.summarize(id, template: .standup)
        await rig.summarizer.settle()
        #expect(try await store.meetingSummary(meetingID: id)?.lines.map(\.kind) == [.overview, .topic])
        #expect(rig.service.requests.count == 3 && rig.summarizer.failures.isEmpty)

        rig.summarizer.summarize(id, template: .general)
        while rig.service.requests.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(rig.summarizer.activities[id] == .writing(part: 1, parts: 1))
        rig.summarizer.cancel(id)
        await rig.summarizer.settle()
        #expect(rig.summarizer.activities.isEmpty && rig.summarizer.failures.isEmpty)
        #expect(try await store.meetingSummary(meetingID: id)?.template == "standup")
    }

    /// Critical memory pressure ends a load and the service with it. That is a lost service, not a failed summary.
    @Test func aLoadThatTheServiceCancelledIsTriedAgain() async throws {
        let lost = SwitchOutcome.refused(.cancelled)
        let rig = try await Rig([.reply(Self.reply)], outcomes: [lost, lost])
        let id = try await rig.meeting()
        rig.summarizer.summarize(id, template: .general)
        await rig.summarizer.settle()
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id) != nil && rig.summarizer.failures.isEmpty)
        // Not for ever.
        let gone = try await Rig([.reply(Self.reply)], outcomes: [lost, lost, lost])
        let other = try await gone.meeting()
        gone.summarizer.summarize(other, template: .general)
        await gone.summarizer.settle()
        #expect(gone.summarizer.failures[other] == .modelFailed && gone.service.activations.count == 3)
    }

    @Test func anEditedSummaryIsNotReplacedByItself() async throws {
        let rig = try await Rig([.reply(Self.reply), .reply(Self.reply)])
        let id = try await rig.meeting()
        await rig.summarizer.transcriptWritten(id)
        await rig.summarizer.settle()
        let line = try #require(try await rig.temporary.store.meetingSummary(meetingID: id)?.lines.first)
        _ = try await rig.temporary.store.editMeetingSummaryLine(id: line.id, .text("My words"), at: Self.date)
        await rig.summarizer.transcriptWritten(id)
        #expect(rig.summarizer.activities.isEmpty && rig.service.requests.count == 1)
    }

    @Test func launchWritesWhatAQuitInterruptedOnceThereIsAModel() async throws {
        let rig = try await Rig([.reply(Self.reply)])
        let id = try await rig.temporary.store.finishedMeeting(at: Date(), turns: Self.turns)
        let summarizer = MeetingSummarizer(
            .init(
                store: rig.temporary.store, service: rig.service, model: { rig.model }, isRecording: { false },
                settings: rig.settings))
        await summarizer.recover()
        await summarizer.settle()
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id) != nil)
    }

    /// The attempt is written down before the work. A crash leaves it there, and then only the person starts again.
    @Test func anAttemptThatNeverEndedIsNotStartedAgainByItself() async throws {
        let rig = try await Rig([.hang(.writing), .reply(Self.reply)])
        let id = try await rig.temporary.store.finishedMeeting(at: Date(), turns: Self.turns)
        await rig.summarizer.transcriptWritten(id)
        #expect(MeetingSettings(defaults: rig.defaults).unfinishedSummaries == [id])
        for await activity in Observations({ rig.summarizer.activities[id] }) where activity != .queued { break }
        #expect(await eventually { rig.service.requests.count == 1 })
        // The next launch, with nothing cleaned up: the first summarizer never returns.
        let settings = MeetingSettings(defaults: rig.defaults)
        let next = MeetingSummarizer(
            .init(
                store: rig.temporary.store, service: rig.service, model: { rig.model }, isRecording: { false },
                settings: settings))
        #expect(next.failures[id] == .interrupted)
        await next.recover()
        await next.transcriptWritten(id)
        next.cancel(id)
        #expect(next.activities.isEmpty && next.failures[id] == .interrupted)
        #expect(rig.service.requests.count == 1 && settings.unfinishedSummaries == [id])
        // Try Again.
        next.summarize(id, template: .general)
        await next.settle()
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id) != nil)
        #expect(next.failures.isEmpty && settings.unfinishedSummaries.isEmpty)
    }

    @Test func aCancelledSummaryStaysCancelledUntilAskedFor() async throws {
        let rig = try await Rig([.hang(.writing), .reply(Self.reply)])
        let id = try await rig.temporary.store.finishedMeeting(at: Date(), turns: Self.turns)
        await rig.summarizer.transcriptWritten(id)
        for await activity in Observations({ rig.summarizer.activities[id] })
        where activity == .writing(part: 1, parts: 1) { break }
        while rig.service.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        rig.summarizer.cancelForGood(id)
        let next = MeetingSummarizer(
            .init(
                store: rig.temporary.store, service: rig.service, model: { rig.model }, isRecording: { false },
                settings: MeetingSettings(defaults: rig.defaults)))
        await next.recover()
        await next.transcriptWritten(id)
        #expect(next.activities.isEmpty && next.failures.isEmpty)
        next.summarize(id, template: .general)
        await next.settle()
        #expect(try await rig.temporary.store.meetingSummary(meetingID: id) != nil)
        #expect(MeetingSettings(defaults: rig.defaults).cancelledSummaries.isEmpty)
    }

    @Test func everyEndAndAnOrdinaryQuitTakeTheAttemptOffTheList() async throws {
        let rig = try await Rig([.cancelled, .cancelled, .cancelled, .hang(.writing), .hang(.writing)])
        let id = try await rig.meeting()
        rig.summarizer.summarize(id, template: .general)
        await rig.summarizer.settle()
        #expect(rig.summarizer.failures[id] == .modelFailed && rig.settings.unfinishedSummaries.isEmpty)
        rig.summarizer.summarize(id, template: .general)
        #expect(rig.settings.unfinishedSummaries == [id])
        rig.summarizer.cancel(id)
        #expect(rig.settings.unfinishedSummaries.isEmpty && rig.summarizer.failures.isEmpty)
        rig.summarizer.summarize(id, template: .general)
        rig.summarizer.applicationWillTerminate()
        #expect(MeetingSettings(defaults: rig.defaults).unfinishedSummaries.isEmpty)
        rig.summarizer.cancel(id)
    }

    // MARK: Editing from both places

    @Test func oneUndoStackRevertsAndRepeatsEditsFromEitherPlace() async throws {
        let rig = try await Rig([.reply(Self.reply)])
        let store = rig.temporary.store
        let id = try await rig.meeting()
        rig.summarizer.summarize(id, template: .general)
        await rig.summarizer.settle()
        // Each click is its own step, as it is in the app's event loop.
        let manager = UndoManager()
        manager.groupsByEvent = false
        let editor = MeetingSummaryEditor(store: store, undoManager: { manager })
        let action = try #require(try await store.meetingSummary(meetingID: id)?.lines.first { $0.kind == .action })
        await editor.apply(.add(ids: [action.id]))
        #expect(manager.undoActionName == "Add Action Item")
        await editor.apply(.setStatus(id: action.id, .done))
        #expect(try await store.meetingSummary(meetingID: id)?.lines.first { $0.id == action.id }?.status == .done)
        #expect(manager.undoActionName == "Complete Action Item")
        func status() async throws -> ActionItemStatus? { try await store.actionItems().first?.line.status }
        func wait(_ expected: ActionItemStatus) async throws {
            for _ in 0..<500 {
                if try await status() == expected { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("the status never became \(expected)")
        }
        manager.undo()
        try await wait(.open)
        manager.redo()
        try await wait(.done)
        manager.undo()
        try await wait(.open)
        #expect(try await store.actionItems().count == 1)
    }

    @Test func oneUndoTakesBackAddAllAndADismissal() async throws {
        let rig = try await Rig([])
        let store = rig.temporary.store
        let id = try await rig.meeting()
        let input = try #require(try await store.meetingSummaryInput(id: id))
        let cited = input.segments[0].id
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: ["Send the budget", "Book the venue"].map {
                    .init(kind: .action, text: $0, segmentIDs: [cited])
                }), for: input, at: Self.date)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let editor = MeetingSummaryEditor(store: store, undoManager: { manager })
        func content() async throws -> MeetingSummaryViewState.Content {
            MeetingSummaryMapping.content(
                try #require(try await store.meetingSummary(meetingID: id)), speakers: .init(), timeZone: .gmt,
                locale: Locale(identifier: "en_US"))
        }
        func wait(added: Int, suggested: Int) async throws {
            for _ in 0..<500 {
                let shown = try await content()
                if shown.actions.count == added, shown.suggestions.count == suggested { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("never \(added) added and \(suggested) suggested")
        }
        try await wait(added: 0, suggested: 2)
        await editor.apply(.add(ids: try await content().suggestions.map(\.id)))
        try await wait(added: 2, suggested: 0)
        #expect(manager.undoActionName == "Add All")
        manager.undo()
        try await wait(added: 0, suggested: 2)
        #expect(!manager.canUndo)
        await editor.apply(.dismiss(id: try #require(try await content().suggestions.first).id))
        try await wait(added: 0, suggested: 1)
        manager.undo()
        try await wait(added: 0, suggested: 2)
        #expect(try await store.actionItems().isEmpty)
    }

    // MARK: What the page says

    @Test func everyStateHasItsSentence() {
        func state(
            _ activity: MeetingSummarizer.Activity? = nil, _ failure: MeetingSummarizer.Failure? = nil,
            short: Bool = false, model: MeetingSummaryModel = .ready(ModelRegistry.qwen35_9B), gigabytes: UInt64 = 16,
            free: Int64 = 0, choices: [ModelSpec]? = [ModelRegistry.qwen35_9B, ModelRegistry.qwen4_35BA3B],
            record: MeetingSummaryRecord? = nil
        ) -> MeetingSummaryViewState {
            MeetingSummaryMapping.state(
                record: record, activity: activity, failure: failure, tooShort: short,
                machine: .init(model: model, choices: choices, memoryBytes: gigabytes << 30, freeBytes: free),
                speakers: .init(), defaultTemplate: .general)
        }
        #expect(state().notice?.button == .summarize && state().canSummarize)
        #expect(state(short: true).notice?.text == "Too little was said to summarize.")
        #expect(!state(short: true).canSummarize)
        #expect(state(model: .missing).notice?.button == .openModels)
        let models = "Qwen3.5-9B or Qwen4-35B-A3B (4-bit)"
        #expect(state(model: .missing).notice?.detail?.hasPrefix("Download \(models) once.") == true)
        let more = MeetingSummaryViewState.Notice(text: "Meeting summaries need a Mac with more memory.")
        for model in [MeetingSummaryModel.missing, .unsuitable(ModelRegistry.qwen35_4B)] {
            #expect(state(model: model, choices: []).notice == more && !state(model: model, choices: []).canSummarize)
        }
        let failed = state(nil, .interrupted, model: .unsuitable(ModelRegistry.qwen35_4B))
        let why = MeetingSummaryViewState.Notice(
            text: "Qwen3.5-4B isn't accurate enough for meeting summaries.",
            detail: "Choose \(models) in Settings › Models.", button: .openModels)
        #expect(failed.notice == why && !failed.canSummarize)
        let compact = state(
            model: .unsuitable(ModelRegistry.qwen4_35BA3B3bit), gigabytes: 32, choices: [ModelRegistry.qwen35_9B])
        #expect(
            compact.notice
                == .init(
                    text: "Qwen4-35B-A3B (3-bit) isn't accurate enough for meeting summaries.",
                    detail: "Choose Qwen3.5-9B in Settings › Models.", button: .openModels))
        // Nobody has judged this one.
        #expect(
            state(model: .unsuitable(ModelRegistry.qwen36_35BA3B), choices: nil).notice
                == .init(
                    text: "Qwen3.6-35B-A3B hasn't passed Halo's test for meeting summaries.", button: .openModels))
        let dropped = state(.waitingForMemory, model: .unsuitable(ModelRegistry.qwen35_4B))
        #expect(dropped.progress == nil && dropped.notice == why)
        #expect(
            state(short: true, model: .unsuitable(ModelRegistry.qwen35_4B)).notice?.text
                == "Too little was said to summarize.")
        #expect(state(nil, .unsupported).notice?.button == .tryAgain)
        #expect(state(.pausedForDictation).progress?.text == "Paused while you dictate")
        #expect(state(.writing(part: 2, parts: 5)).progress?.detail == "Part 2 of 5")
        #expect(
            state(.waitingForMemory, gigabytes: 8, free: 3_000_000_000).progress?.detail
                == "Close other apps to free about 1.8 GB. Halo goes on by itself.")
        #expect(state(.writing(part: 1, parts: 1)).notice == nil)
    }

    // MARK: Export

    @Test func exportsKeepCitationsAndNeverRunSpokenMarkup() async throws {
        let rig = try await Rig([.reply(Self.reply)])
        var turns = Self.turns
        turns.append((.others, "Type [link](http://x) and <b>bold</b> # heading"))
        let id = try await rig.meeting(turns)
        rig.summarizer.summarize(id, template: .general)
        await rig.summarizer.settle()
        let page = MeetingPageModel(
            id: id,
            context: MeetingPageContext(
                store: rig.temporary.store, coordinator: nil, languageSupport: { _ in .live },
                echoModel: { .downloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {}))
        await page.refresh()
        let state = try #require(page.state)
        func written() async throws -> MeetingSummaryViewState.Content {
            let record = try #require(try await rig.temporary.store.meetingSummary(meetingID: id))
            return MeetingSummaryMapping.content(
                record, speakers: .init(), timeZone: .gmt, locale: Locale(identifier: "en_US"))
        }
        // A suggestion nobody added is in neither file.
        let suggested = try await written()
        #expect(suggested.suggestions.count == 1 && suggested.actions.isEmpty)
        #expect(!MeetingExport.markdown(state, summary: suggested).contains("- [ ]"))
        let early = try #require(MeetingExport.pdf(state, summary: suggested))
        #expect(try #require(PDFDocument(data: early)?.string).contains("Action items") == false)
        #expect(!MeetingExport.markdown(state, summary: suggested).contains(MeetingSummaryViewState.nothing))
        let empty = MeetingSummaryViewState.Content(
            overview: [], decisions: [], actions: [], topics: [], hallmark: "")
        #expect(MeetingExport.markdown(state, summary: empty).contains(MeetingSummaryViewState.nothing))
        _ = try await rig.temporary.store.editMeetingSummaryLine(
            id: suggested.suggestions[0].id, .status(.open), at: Self.date)
        let content = try await written()
        let text = MeetingExport.markdown(state, summary: content)
        #expect(text.hasPrefix("# Planning\n"))
        #expect(text.contains("- [ ] Send the budget to the team (\u{2068}Me\u{2069}) [0:06](#^t-"))
        #expect(text.contains(##"\[link\](http://x) and \<b>bold\</b> \# heading"##))
        // Every link has its block.
        let links = text.matches(of: /\(#(\^t-[a-z0-9-]+)\)/).map { String($0.1) }
        #expect(!links.isEmpty && links.allSatisfy { text.contains(" \($0)\n") })
        let pdf = try #require(MeetingExport.pdf(state, summary: content))
        let words = try #require(PDFDocument(data: pdf)?.string)
        #expect(words.contains("Send the budget to the team") && words.contains("0:06"))
        #expect(words.contains("marketing waits"))
    }

    @Test func aLongExportKeepsItsLastLine() async throws {
        let rig = try await Rig([])
        let turns = (1...600).map {
            (track: $0 % 2 == 0 ? MeetingTrack.me : .others, text: "This is spoken line \($0)")
        }
        let id = try await rig.meeting(turns)
        let page = MeetingPageModel(
            id: id,
            context: MeetingPageContext(
                store: rig.temporary.store, coordinator: nil, languageSupport: { _ in .live },
                echoModel: { .downloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {}))
        await page.refresh()
        let state = try #require(page.state)
        let document = try #require(MeetingExport.pdf(state, summary: nil).flatMap { PDFDocument(data: $0) })
        #expect(document.pageCount > 5 && document.string?.contains("spoken line 600") == true)
    }
}
