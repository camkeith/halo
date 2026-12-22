import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// Whether nobody is using the Mac, so indexing may (add-context-retrieval D9). This is the rule for indexing. The
/// Vault still has its own, `VaultExchange.isIdle`, which counts input alone; a later change joins the two.
nonisolated enum IdleCheck {
    static let inputSeconds: TimeInterval = 10
    /// A film or a call keeps the display on without any input, so the Mac is in use. An app that never lets go of the
    /// display must not stop the index for good, so after this long without input the Mac counts as idle again.
    static let watchingSeconds: TimeInterval = 3 * 60 * 60

    static func isIdle(secondsSinceInput: TimeInterval, displayAssertions: Int) -> Bool {
        guard secondsSinceInput >= inputSeconds else { return false }
        return displayAssertions == 0 || secondsSinceInput >= watchingSeconds
    }

    static func isIdle() -> Bool {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return false }
        return isIdle(
            secondsSinceInput: CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput),
            displayAssertions: displayAssertions())
    }

    /// How much holds the display on, as one number for the whole Mac. Which apps do so is never read.
    static func displayAssertions() -> Int {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
            let levels = status?.takeRetainedValue() as? [String: Int]
        else { return 0 }
        return levels[kIOPMAssertPreventUserIdleDisplaySleep as String] ?? 0
    }
}
