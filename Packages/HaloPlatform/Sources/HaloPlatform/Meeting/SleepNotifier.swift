import Dispatch
import IOKit
import IOKit.pwr_mgt
import Synchronization

/// Forced sleep and wake (add-meeting-capture D5). `willSleep` receives an acknowledgement that the system waits
/// for (up to 30 s): the coordinator stops and saves the meeting, then calls it. Tests pass a fake.
public protocol SleepNotifier: AnyObject, Sendable {
    /// Starts delivering. `willSleep` must call its acknowledgement exactly once, after the meeting is saved.
    func start(
        willSleep: @escaping @Sendable (_ acknowledge: @escaping @Sendable () -> Void) -> Void,
        didWake: @escaping @Sendable () -> Void)
    func stop()
}

/// `IORegisterForSystemPower`: on `kIOMessageSystemWillSleep` it hands the coordinator an acknowledgement that calls
/// `IOAllowPowerChange` only once the coordinator has saved; idle sleep queries are allowed at once (the power
/// assertion already refuses idle sleep while recording); `kIOMessageSystemHasPoweredOn` is the wake.
/// `NSWorkspace.willSleepNotification` cannot delay sleep, so it is not used for this.
public final class SystemSleepNotifier: SleepNotifier {
    // iokit_common_msg(0x270), (0x280) and (0x300) under sys_iokit | sub_iokit_common.
    static let canSystemSleep: UInt32 = 0xE000_0270
    static let systemWillSleep: UInt32 = 0xE000_0280
    static let systemHasPoweredOn: UInt32 = 0xE000_0300

    private struct Registration {
        var rootPort: io_connect_t
        var notifier: io_object_t
        var port: IONotificationPortRef
    }

    private struct Handlers {
        var willSleep: @Sendable (@escaping @Sendable () -> Void) -> Void
        var didWake: @Sendable () -> Void
    }

    /// Allows one power change once, however often the acknowledgement is called.
    private final class Acknowledgement: Sendable {
        private let done = Atomic(false)
        private let rootPort: io_connect_t
        private let notificationID: Int

        init(rootPort: io_connect_t, notificationID: Int) {
            self.rootPort = rootPort
            self.notificationID = notificationID
        }

        func allow() {
            guard !done.exchange(true, ordering: .sequentiallyConsistent) else { return }
            IOAllowPowerChange(rootPort, notificationID)
        }
    }

    private let queue = DispatchQueue(label: "halo.sleep-notifier")
    private let registration = Mutex<Registration?>(nil)
    private let handlers = Mutex<Handlers?>(nil)

    public init() {}

    deinit { stop() }

    public func start(
        willSleep: @escaping @Sendable (_ acknowledge: @escaping @Sendable () -> Void) -> Void,
        didWake: @escaping @Sendable () -> Void
    ) {
        handlers.withLock { $0 = Handlers(willSleep: willSleep, didWake: didWake) }
        registration.withLock { registration in
            guard registration == nil else { return }
            var port: IONotificationPortRef?
            var notifier: io_object_t = 0
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let rootPort = IORegisterForSystemPower(refcon, &port, Self.callback, &notifier)
            guard rootPort != 0, let port else { return }
            IONotificationPortSetDispatchQueue(port, queue)
            registration = Registration(rootPort: rootPort, notifier: notifier, port: port)
        }
    }

    public func stop() {
        registration.withLock { registration in
            guard var current = registration else { return }
            IODeregisterForSystemPower(&current.notifier)
            IONotificationPortDestroy(current.port)
            IOServiceClose(current.rootPort)
            registration = nil
        }
        handlers.withLock { $0 = nil }
    }

    private static let callback: IOServiceInterestCallback = { refcon, _, messageType, argument in
        guard let refcon else { return }
        let notifier = Unmanaged<SystemSleepNotifier>.fromOpaque(refcon).takeUnretainedValue()
        notifier.handle(messageType, notificationID: Int(bitPattern: argument))
    }

    private func handle(_ messageType: UInt32, notificationID: Int) {
        guard let rootPort = registration.withLock({ $0?.rootPort }) else { return }
        let current = handlers.withLock { $0 }
        switch messageType {
        case Self.canSystemSleep:
            IOAllowPowerChange(rootPort, notificationID)
        case Self.systemWillSleep:
            let acknowledgement = Acknowledgement(rootPort: rootPort, notificationID: notificationID)
            if let current {
                current.willSleep { acknowledgement.allow() }
            } else {
                acknowledgement.allow()
            }
        case Self.systemHasPoweredOn:
            current?.didWake()
        default:
            break
        }
    }
}
