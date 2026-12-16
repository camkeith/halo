import Foundation
import IOKit
import Synchronization

/// The lid as `IOPMrootDomain` reports it (add-dictation D6): Apple silicon MacBooks disconnect the built-in
/// microphone in hardware while the lid is closed. A desktop Mac has no lid and reads open. No entitlement needed.
public enum ClamshellState: Sendable, Equatable {
    case open
    case closed

    /// `AppleClamshellState` on `IOPMrootDomain`; a missing service or property reads open.
    public static func read() -> ClamshellState {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != IO_OBJECT_NULL else { return .open }
        defer { IOObjectRelease(rootDomain) }
        let property = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, nil, 0)
        return (property?.takeRetainedValue() as? Bool) == true ? .closed : .open
    }

    /// `kIOPMMessageClamshellStateChange`: `iokit_family_msg(sub_iokit_powermanagement, 0x100)`, a C macro Swift
    /// does not import (`sys_iokit` 0xE0000000, `sub_iokit_powermanagement` 0x34000).
    static let changeMessage: UInt32 = 0xE000_0000 | 0x0003_4000 | 0x100

    /// The lid state after each change, from the `kIOPMMessageClamshellStateChange` interest notification. The
    /// notification ends when the stream's consumer stops.
    public static func changes() -> AsyncStream<ClamshellState> {
        let (stream, continuation) = AsyncStream.makeStream(of: ClamshellState.self)
        let observation = Observation(continuation)
        continuation.onTermination = { _ in observation.cancel() }
        observation.start()
        return stream
    }

    /// Owns the notification port and the interest notifier; the C callback reaches it through `refcon`.
    private final class Observation: Sendable {
        private struct Handles {
            var port: IONotificationPortRef?
            var notifier: io_object_t = IO_OBJECT_NULL
        }

        let continuation: AsyncStream<ClamshellState>.Continuation
        private let queue = DispatchQueue(label: "io.github.camkeith.halo.clamshell")
        private let handles = Mutex(Handles())

        init(_ continuation: AsyncStream<ClamshellState>.Continuation) {
            self.continuation = continuation
        }

        /// Registers on a private queue; the registration holds one retain of `self` until `cancel()`.
        func start() {
            let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            guard rootDomain != IO_OBJECT_NULL else { return }
            defer { IOObjectRelease(rootDomain) }
            // The port is created under the lock, so it never leaves the lock's region (Swift 6 sending rules).
            handles.withLock { handles in
                guard handles.port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
                IONotificationPortSetDispatchQueue(port, queue)
                let refcon = Unmanaged.passRetained(self).toOpaque()
                var notifier = io_object_t(IO_OBJECT_NULL)
                let status = IOServiceAddInterestNotification(
                    port, rootDomain, kIOGeneralInterest,
                    { refcon, _, messageType, _ in
                        guard let refcon, messageType == ClamshellState.changeMessage else { return }
                        let observation = Unmanaged<Observation>.fromOpaque(refcon).takeUnretainedValue()
                        observation.continuation.yield(ClamshellState.read())
                    }, refcon, &notifier)
                guard status == KERN_SUCCESS else {
                    Unmanaged<Observation>.fromOpaque(refcon).release()
                    IONotificationPortDestroy(port)
                    return
                }
                handles.port = port
                handles.notifier = notifier
            }
        }

        func cancel() {
            let registered = handles.withLock { handles -> Bool in
                guard let port = handles.port else { return false }
                IOObjectRelease(handles.notifier)
                IONotificationPortDestroy(port)
                handles.port = nil
                handles.notifier = IO_OBJECT_NULL
                return true
            }
            // Released on the notification queue, after any callback already in flight.
            if registered { queue.async { Unmanaged.passUnretained(self).release() } }
        }
    }
}
