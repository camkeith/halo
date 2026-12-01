import Foundation
import HaloCore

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
