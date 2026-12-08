import Foundation
import HaloCore

/// Watches the kernel's memory-pressure notices (D10). The mask includes `.normal`: a source delivers only the
/// events in its mask, and paused background work resumes on a normal notice.
public final class MemoryPressureMonitor: @unchecked Sendable {
    public static var productionMask: DispatchSource.MemoryPressureEvent { [.normal, .warning, .critical] }

    // Set once in init; a dispatch source is safe to use from any thread.

    private let source: any DispatchSourceMemoryPressure

    /// Starts watching; `handler` runs on a utility queue for every notice.
    public init(handler: @escaping @Sendable (LLMPressure) -> Void) {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: Self.productionMask, queue: .global(qos: .utility))
        source.setEventHandler { [weak source] in
            guard let event = source?.data else { return }
            handler(Self.level(event))
        }
        self.source = source
        source.activate()
    }

    deinit { source.cancel() }

    static func level(_ event: DispatchSource.MemoryPressureEvent) -> LLMPressure {
        if event.contains(.critical) { return .critical }
        if event.contains(.warning) { return .warning }
        return .normal
    }
}
