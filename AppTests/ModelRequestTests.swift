import Foundation
import HaloCore
import Observation
import Testing

@testable import Halo

@MainActor @Suite(.timeLimit(.minutes(1))) struct ModelRequestTests {
    @Observable @MainActor final class World {
        var model: MeetingSummaryModel = .ready(ModelRegistry.qwen35_9B)
        var recording = false
        @ObservationIgnored var pauses: [Duration] = []
        @ObservationIgnored var phases: [ModelRequest.Phase] = []
        @ObservationIgnored var text: [LLMStreamEvent.Kind] = []

        func request(
            _ service: FakeModelService, initiator: LoadInitiator = .owner, waits: Bool = false
        ) -> ModelRequest {
            let isRecording: @MainActor () -> Bool = { self.recording }
            return ModelRequest(
                .init(
                    service: service, model: { self.model }, isRecording: waits ? isRecording : nil,
                    sleep: { duration in
                        await MainActor.run { self.pauses.append(duration) }
                        try Task.checkCancellation()
                    }),
                initiator: initiator)
        }

        func send(_ request: ModelRequest) async throws -> LLMResult {
            try await request.generate(
                LLMRequest(role: .rewrite, messages: [.init(role: .user, content: "Hello")], maxTokens: 10),
                onPhase: { self.phases.append($0) }, onText: { self.text.append($0) })
        }
    }

    @Test func itSelectsTheModelAndPassesTheReplyOn() async throws {
        let world = World()
        let gate = FakeModelService.Gate()
        let service = FakeModelService([
            { request, send in
                send(.phase(.loading(fraction: 0)))
                send(.text("One "))
                send(.replaceText("One two"))
                await gate.wait()
                return FakeModelService.result("One two", request)
            }
        ])
        let sent = Task { try await world.send(world.request(service)) }
        // The reply ends the request, and with it the events, so it waits until they were handed over.
        #expect(await eventually { world.text.count == 2 })
        gate.open()
        let result = try await sent.value
        #expect(result.text == "One two" && result.finish == .stop)
        #expect(world.phases == [.sending, .service(.loading(fraction: 0))])
        #expect(world.text == [.text("One "), .replaceText("One two")])
        #expect(service.activations.map(\.initiator) == [.owner])
        #expect(service.activations.map(\.spec.id) == [ModelRegistry.qwen35_9B.id])
        #expect(service.requests.map(\.expectedModelID) == [ModelRegistry.qwen35_9B.id])
    }

    @Test func withoutAModelItSaysSo() async throws {
        let world = World()
        let service = FakeModelService([])
        world.model = .missing
        await #expect(throws: ModelRequest.Failure.noModel) { try await world.send(world.request(service)) }
        world.model = .unsuitable(ModelRegistry.qwen35_4B)
        await #expect(throws: ModelRequest.Failure.unsuitableModel) { try await world.send(world.request(service)) }
        #expect(service.activations.isEmpty && service.requests.isEmpty)
    }

    @Test func itWaitsForAModelOnItsWay() async throws {
        let world = World()
        world.model = .preparing
        let service = FakeModelService([FakeModelService.reply("Done")])
        let running = Task { try await world.send(world.request(service)) }
        while world.phases.isEmpty { await Task.yield() }
        #expect(world.phases == [.waitingForModel] && service.requests.isEmpty)
        world.model = .ready(ModelRegistry.qwen35_4B)
        #expect(try await running.value.text == "Done")
        #expect(service.requests.map(\.expectedModelID) == [ModelRegistry.qwen35_4B.id])
    }

    @Test func onlyACallerThatWaitsStopsForARecording() async throws {
        let world = World()
        world.recording = true
        let now = FakeModelService([FakeModelService.reply("Now")])
        #expect(try await world.send(world.request(now)).text == "Now")

        world.phases = []
        let later = FakeModelService([FakeModelService.reply("Later")])
        let running = Task { try await world.send(world.request(later, initiator: .background, waits: true)) }
        while world.phases.isEmpty { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(world.phases == [.waitingForRecording] && later.activations.isEmpty)
        world.recording = false
        #expect(try await running.value.text == "Later")
    }

    @Test func cancellingWhileItWaitsSendsNothing() async throws {
        let world = World()
        world.recording = true
        let service = FakeModelService([FakeModelService.reply("Late")])
        let running = Task { try await world.send(world.request(service, initiator: .background, waits: true)) }
        while world.phases.isEmpty { await Task.yield() }
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        world.recording = false
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.activations.isEmpty && service.requests.isEmpty)
    }

    /// A summary or a command that is cancelled tells the service, which would otherwise write to its token limit.
    @Test(arguments: [LoadInitiator.owner, .background])
    func cancellingWhileItWritesTellsTheService(_ initiator: LoadInitiator) async throws {
        let world = World()
        let service = FakeModelService([FakeModelService.hang(.phase(.writing))])
        let running = Task { try await world.send(world.request(service, initiator: initiator)) }
        #expect(await eventually { world.phases.count >= 2 })
        running.cancel()
        #expect(await eventually { service.cancels.count == 1 })
        // A service that never heard the cancel would write on: end it here, so the test fails instead of hanging.
        service.endUnheard()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(service.cancels == service.requests.map(\.id) && service.cancels.count == 1)
    }

    @Test func aLostRequestIsSentAgain() async throws {
        let world = World()
        let once = FakeModelService([FakeModelService.lost, FakeModelService.reply("Again")])
        #expect(try await world.send(world.request(once)).text == "Again")
        #expect(Set(once.requests.map(\.id)).count == 2 && world.pauses == [.seconds(5)])
        #expect(world.phases.filter { $0 == .sending }.count == 2)

        // A person gets one more try, work in the background two.
        let person = FakeModelService([])
        await #expect(throws: LLMServiceError.cancelled) { try await world.send(world.request(person)) }
        #expect(person.requests.count == 2)
        let background = FakeModelService([])
        await #expect(throws: LLMServiceError.cancelled) {
            try await world.send(world.request(background, initiator: .background))
        }
        #expect(background.requests.count == 3)
    }

    @Test func tooLittleMemoryIsToldToAPersonAndWaitedForInTheBackground() async throws {
        let refusal = LLMServiceError.notEnoughMemory(neededBytes: 9, freeBytes: 2)
        let world = World()
        for outcome in [SwitchOutcome.queued(neededBytes: 9, freeBytes: 2), .refused(refusal)] {
            let service = FakeModelService([], outcomes: [outcome])
            await #expect(throws: refusal) { try await world.send(world.request(service)) }
            #expect(service.requests.isEmpty)
        }
        let loading = FakeModelService([FakeModelService.error(refusal)])
        await #expect(throws: refusal) { try await world.send(world.request(loading)) }
        #expect(world.pauses.isEmpty)

        let patient = FakeModelService(
            [FakeModelService.error(refusal), FakeModelService.reply("Done")],
            outcomes: [.queued(neededBytes: 9, freeBytes: 2)])
        #expect(try await world.send(world.request(patient, initiator: .background)).text == "Done")
        #expect(world.pauses == [.seconds(5), .seconds(30)])
        #expect(patient.activations.map(\.loadNow) == [false, false, true])
    }
}
