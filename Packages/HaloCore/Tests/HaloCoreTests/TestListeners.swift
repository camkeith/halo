import Foundation
import HaloCore
import os

/// Starts an anonymous listener; the caller keeps `delegate` alive (the property is weak).
func startListener(_ delegate: any NSXPCListenerDelegate) -> NSXPCListener {
    let listener = NSXPCListener.anonymous()
    listener.delegate = delegate
    listener.resume()
    return listener
}

/// Refuses every connection.
final class RejectingDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        false
    }
}

/// Invalidates its connection instead of replying.
final class InvalidatingResponder: NSObject, HaloServiceXPC, Sendable {
    func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        NSXPCConnection.current()?.invalidate()
    }
}

/// Accepts connections like `ServiceListenerDelegate` and counts server-side invalidations.
final class InvalidationCountingDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    let responder: PingResponder
    let invalidations = OSAllocatedUnfairLock(initialState: 0)

    init(responder: PingResponder) {
        self.responder = responder
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: HaloServiceXPC.self)
        connection.exportedObject = responder
        connection.invalidationHandler = { @Sendable [invalidations] in
            invalidations.withLock { $0 += 1 }
        }
        connection.activate()
        return true
    }
}

/// Answers a ping with whether its connection has a remote interface (`version` "remote" or "none"), and when it
/// has one, first sends one stream event to the client's sink (add-ask D4).
final class RemoteInterfaceProbe: NSObject, HaloServiceXPC, Sendable {
    func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        let connection = NSXPCConnection.current()
        let hasRemote = connection?.remoteObjectInterface != nil
        if hasRemote, let sink = connection?.remoteObjectProxy as? any HaloLLMStreamSinkXPC {
            let event = LLMStreamEvent(requestID: UUID(), sequence: 1, kind: .phase(.prefill))
            sink.deliver((try? event.jsonData()) ?? Data())
        }
        let answer = PingReply(kind: .llm, version: hasRemote ? "remote" : "none", build: "1", processID: getpid())
        reply((try? answer.jsonData()) ?? Data())
    }
}

/// A client-side sink that records every event it receives.
final class RecordingSink: NSObject, HaloLLMStreamSinkXPC, Sendable {
    let events = OSAllocatedUnfairLock(initialState: [Data]())

    func deliver(_ event: Data) {
        events.withLock { $0.append(event) }
    }
}
