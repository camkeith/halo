import Foundation
import HaloCore
import Synchronization
import Testing

@Suite struct CleanupPipelineTests {
    /// A fake model that records its requests and answers with a fixed reply.
    final class FakeModel: Sendable {
        let reply: CleanupModelReply
        private let recorded = Mutex<[CleanupModelRequest]>([])

        init(_ reply: CleanupModelReply) { self.reply = reply }

        var requests: [CleanupModelRequest] { recorded.withLock { $0 } }

        func generate(_ request: CleanupModelRequest) async -> CleanupModelReply {
            recorded.withLock { $0.append(request) }
            return reply
        }
    }

    private static let standard = CleanupControl(style: .standard, lists: true, email: false)

    private func run(
        _ transcript: String, route: CleanupRoute = .model, reason: CleanupReason = .none,
        control: CleanupControl = standard, terminal: Bool = false, model: FakeModel
    ) async -> CleanupOutcome {
        await CleanupPipeline.run(
            transcript: transcript, language: .en, route: route, reason: reason, control: control, terminal: terminal,
            generate: model.generate)
    }

    @Test func aPassingOutputIsUsed() async {
        let model = FakeModel(CleanupModelReply(text: "So we ship it on Friday.", failure: nil, modelMilliseconds: 84))
        let outcome = await run("um so we ship it on friday", model: model)
        #expect(
            outcome
                == CleanupOutcome(
                    text: "So we ship it on Friday.", route: .model, reason: .none, trip: nil, modelMilliseconds: 84))
    }

    @Test func aTrippingOutputFallsBackToRules() async {
        let model = FakeModel(
            CleanupModelReply(text: "So we ship it, Superwhisper.", failure: nil, modelMilliseconds: 90))
        let outcome = await run("um so we ship it", model: model)
        #expect(outcome.route == .rules)
        #expect(outcome.reason == .guardTripped)
        #expect(outcome.trip == .novelWord)
        #expect(outcome.text == "so we ship it")
        #expect(outcome.modelMilliseconds == 90)
    }

    @Test(arguments: [
        (CleanupModelFailure.modelNotReady, CleanupReason.modelNotReady),
        (.tooLong, .tooLong),
        (.deadline, .deadline),
        (.modelFailed, .modelFailed),
    ])
    func eachFailureUsesThePrePass(failure: CleanupModelFailure, reason: CleanupReason) async {
        let model = FakeModel(CleanupModelReply(text: nil, failure: failure, modelMilliseconds: nil))
        let outcome = await run("um so we we ship it", model: model)
        #expect(
            outcome
                == CleanupOutcome(
                    text: "so we ship it", route: .rules, reason: reason, trip: nil, modelMilliseconds: nil))
    }

    @Test func anEmDashNeverReachesTheOutcome() async {
        let model = FakeModel(
            CleanupModelReply(text: "We ship Friday \u{2014} maybe Monday.", failure: nil, modelMilliseconds: 70))
        let outcome = await run("we ship friday maybe monday", model: model)
        #expect(outcome.text == "We ship Friday, maybe Monday.")
        #expect(!outcome.text.contains("\u{2014}"))
        #expect(outcome.route == .model)
    }

    @Test func rulesAndNoneNeverAskTheModel() async {
        let model = FakeModel(CleanupModelReply(text: "x", failure: nil, modelMilliseconds: 1))
        let rules = await run(
            "um git status new line", route: .rules, reason: .rulesOnlyApp, terminal: true, model: model)
        #expect(
            rules
                == CleanupOutcome(
                    text: "git status new line", route: .rules, reason: .rulesOnlyApp, trip: nil, modelMilliseconds: nil
                ))
        let none = await run("hello new line world um", route: .none, reason: .off, model: model)
        #expect(
            none
                == CleanupOutcome(
                    text: "hello\nworld um", route: .none, reason: .off, trip: nil, modelMilliseconds: nil))
        #expect(model.requests.isEmpty)
    }

    @Test func theRequestCarriesThePrePassAndTheControl() async {
        let control = CleanupControl(style: .casual, lists: false, email: true)
        let model = FakeModel(CleanupModelReply(text: "So I was thinking.", failure: nil, modelMilliseconds: 60))
        _ = await run("um so I was I was thinking", control: control, model: model)
        #expect(
            model.requests == [
                CleanupModelRequest(text: "so I was thinking", control: control, deadlineMilliseconds: 250)
            ])
    }

    @Test func veryCasualOnTheRulesRouteHasNoFinalPeriod() async {
        let control = CleanupControl(style: .veryCasual, lists: true, email: false)
        let model = FakeModel(CleanupModelReply(text: "x", failure: nil, modelMilliseconds: 1))
        let outcome = await run("Sounds good period", route: .rules, reason: .lowPower, control: control, model: model)
        #expect(outcome.text == "sounds good")
        let fallback = FakeModel(CleanupModelReply(text: nil, failure: .deadline, modelMilliseconds: nil))
        let late = await run("Sounds good period", control: control, model: fallback)
        #expect(late.text == "sounds good")
        let modelRoute = FakeModel(
            CleanupModelReply(text: "Sounds good, see you then.", failure: nil, modelMilliseconds: 50))
        let used = await run("sounds good see you then", control: control, model: modelRoute)
        #expect(used.text == "sounds good, see you then")
        #expect(used.route == .model)
    }

    @Test func noneKeepsTheStyleOff() async {
        let control = CleanupControl(style: .veryCasual, lists: true, email: false)
        let model = FakeModel(CleanupModelReply(text: "x", failure: nil, modelMilliseconds: 1))
        let outcome = await run("Sounds good.", route: .none, reason: .off, control: control, model: model)
        #expect(outcome.text == "Sounds good.")
    }

    // MARK: Glossary (add-personalization D7)

    private static let glossary = Glossary(entries: [
        GlossaryEntry(canonical: "pgvector"), GlossaryEntry(canonical: "Cameron"),
    ])

    private func run(_ transcript: String, glossary: Glossary, route: CleanupRoute = .model, model: FakeModel) async
        -> CleanupOutcome
    {
        await CleanupPipeline.run(
            transcript: transcript, language: .en, route: route, reason: .none, control: Self.standard,
            terminal: false, glossary: glossary, generate: model.generate)
    }

    @Test func snapTwoRestoresATermTheModelRespaced() async {
        let model = FakeModel(
            CleanupModelReply(text: "We index it with PG vector.", failure: nil, modelMilliseconds: 80))
        let outcome = await run("we index it with pgvector", glossary: Self.glossary, model: model)
        #expect(outcome.route == .model)
        #expect(outcome.trip == nil)
        #expect(outcome.text == "We index it with pgvector.")
    }

    @Test func aDroppedTermTripsTheGlossaryLock() async {
        let model = FakeModel(CleanupModelReply(text: "Send the build to Mark.", failure: nil, modelMilliseconds: 80))
        let outcome = await run(
            "send the build to Cameron no wait send the build to Mark", glossary: Self.glossary, model: model)
        #expect(outcome.route == .rules)
        #expect(outcome.reason == .guardTripped)
        #expect(outcome.trip == .glossaryLock)
        #expect(outcome.text.contains("Cameron"))
        // Without a glossary the same output passes the guard.
        let plain = await run(
            "send the build to Cameron no wait send the build to Mark", glossary: .empty, model: model)
        #expect(plain.route == .model)
    }

    @Test func theRuleRouteNeverSnaps() async {
        let model = FakeModel(CleanupModelReply(text: "unused", failure: nil, modelMilliseconds: 1))
        let outcome = await run("we use PG vector", glossary: Self.glossary, route: .rules, model: model)
        #expect(outcome.text.contains("PG vector"))
        #expect(model.requests.isEmpty)
    }

    /// The glossary never reaches the model: its request carries only the text, the control line and the deadline.
    @Test func theModelRequestCarriesNoGlossary() async {
        let model = FakeModel(CleanupModelReply(text: "We use pgvector.", failure: nil, modelMilliseconds: 80))
        _ = await run("we use pgvector", glossary: Self.glossary, model: model)
        #expect(model.requests.map(\.text) == ["we use pgvector"])
    }

    /// Very casual takes the final period inside the pipeline, before the app's style finisher sees the text, so the
    /// outcome has to report it for the next dictation to put it back (add-writing-styles-and-languages D4).
    @Test func veryCasualReportsTheDroppedPeriodOnBothRoutes() async {
        let casual = CleanupControl(style: .veryCasual, lists: true, email: false)
        let model = FakeModel(CleanupModelReply(text: "Sounds good.", failure: nil, modelMilliseconds: 40))
        let onModel = await run("sounds good", control: casual, model: model)
        #expect(onModel.route == .model)
        #expect(onModel.text == "sounds good")
        #expect(onModel.droppedFinalPeriod)
        let onRules = await run("sounds good period", route: .rules, control: casual, model: model)
        #expect(onRules.text == "sounds good")
        #expect(onRules.droppedFinalPeriod)
        let standard = await run("sounds good period", route: .rules, model: model)
        #expect(standard.text == "sounds good.")
        #expect(!standard.droppedFinalPeriod)
        let none = await run("sounds good period", route: .none, control: casual, model: model)
        #expect(!none.droppedFinalPeriod)
    }
}
