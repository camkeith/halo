import IOKit.pwr_mgt
import Synchronization

/// Keeps the Mac from idle sleep while a meeting records (add-meeting-capture D5). The coordinator creates it when
/// recording starts or resumes and releases it on pause, stop and quit; tests pass a fake that records the calls.
public protocol PowerAssertion: AnyObject, Sendable {
    /// Holds the assertion; does nothing while it is already held.
    func create()
    /// Releases the assertion; does nothing when none is held.
    func release()
}

/// The IOKit assertion `kIOPMAssertionTypePreventUserIdleSystemSleep` named "Halo is recording a meeting", which
/// Activity Monitor and `pmset -g assertions` show. A forced sleep (lid closed, Apple menu Sleep) is not prevented;
/// `SleepNotifier` handles that.
public final class SystemPowerAssertion: PowerAssertion {
    public static let name = "Halo is recording a meeting"

    private let held = Mutex<IOPMAssertionID?>(nil)

    public init() {}

    deinit { release() }

    public func create() {
        held.withLock { held in
            guard held == nil else { return }
            var assertion = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                Self.name as CFString, &assertion)
            if result == kIOReturnSuccess { held = assertion }
        }
    }

    public func release() {
        held.withLock { held in
            guard let assertion = held else { return }
            IOPMAssertionRelease(assertion)
            held = nil
        }
    }
}
