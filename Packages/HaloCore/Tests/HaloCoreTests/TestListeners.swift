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
