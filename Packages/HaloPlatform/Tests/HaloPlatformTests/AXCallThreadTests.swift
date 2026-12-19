#if !HALO_APP_STORE
    import ApplicationServices
    import Foundation
    import Testing

    @testable import HaloPlatform

    /// QA round 1 F1: an AX call on Halo's own element runs in process on the calling thread, so a write from the AX
    /// queue edited AppKit views off the main thread and trapped. Own-process calls must run on the main thread.
    @Suite struct AXCallThreadTests {
        /// Runs `AXCallThread.run(pid:own:_:)` on a background queue and reports whether the body ran on the main thread.
        private func bodyRanOnMain(pid: pid_t, own: pid_t) async -> Bool {
            await withCheckedContinuation { continuation in
                DispatchQueue(label: "test.ax").async {
                    continuation.resume(returning: AXCallThread.run(pid: pid, own: own) { Thread.isMainThread })
                }
            }
        }

        @Test @MainActor func ownProcessCallsRunOnTheMainThread() async {
            #expect(await bodyRanOnMain(pid: 42, own: 42))
        }

        @Test @MainActor func otherProcessCallsStayOnTheCallingQueue() async {
            #expect(await bodyRanOnMain(pid: 42, own: 7) == false)
        }

        @Test @MainActor func aCallAlreadyOnTheMainThreadRunsInPlace() {
            #expect(AXCallThread.run(pid: 42, own: 42) { Thread.isMainThread })
        }

        @Test func theOwnerOfAnAppElementIsItsPid() {
            let own = ProcessInfo.processInfo.processIdentifier
            #expect(AXCallThread.pid(of: AXUIElementCreateApplication(own)) == own)
        }
    }
#endif
