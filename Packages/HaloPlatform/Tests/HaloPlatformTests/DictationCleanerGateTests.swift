import Foundation
import HaloCore
import HaloPlatform
import Testing
import os

/// The live cleaner's self-test gate (add-model-self-test D10): with the gate closed no XPC call is made.
struct DictationCleanerGateTests {
    /// Refuses every connection and counts the attempts.
    private final class CountingDelegate: NSObject, NSXPCListenerDelegate, Sendable {
        let attempts = OSAllocatedUnfairLock(initialState: 0)

        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            attempts.withLock { $0 += 1 }
            return false
        }
    }

    private let request = CleanupModelRequest(
        text: "so this is a quick check", control: CleanupControl(style: .standard, lists: false, email: false),
        deadlineMilliseconds: 250)

    private func listen(_ delegate: CountingDelegate) -> NSXPCListener {
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        return listener
    }

    @Test("allowsModel false makes no call", .timeLimit(.minutes(1)))
    func allowsModelFalseMakesNoCall() async throws {
        let delegate = CountingDelegate()
        let listener = listen(delegate)
        defer { listener.invalidate() }
        let cleaner = DictationCleaner.live(SpeechServiceClient(endpoint: listener.endpoint), allowsModel: { false })
        let reply = try await cleaner.generate(request)
        #expect(reply.text == nil)
        #expect(reply.failure == .modelNotReady)
        #expect(reply.modelMilliseconds == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(delegate.attempts.withLock { $0 } == 0)
    }

    @Test("allowsModel true reaches the service", .timeLimit(.minutes(1)))
    func allowsModelTrueReachesTheService() async throws {
        let delegate = CountingDelegate()
        let listener = listen(delegate)
        defer { listener.invalidate() }
        let cleaner = DictationCleaner.live(SpeechServiceClient(endpoint: listener.endpoint), allowsModel: { true })
        await #expect(throws: (any Error).self) { try await cleaner.generate(request) }
        #expect(delegate.attempts.withLock { $0 } >= 1)
    }
}
