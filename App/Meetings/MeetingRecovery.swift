import Foundation
import HaloData

/// Meetings a crash or a quit left without a final transcript (add-meeting-capture D6, D11). `LocalStore.open()`
/// already closed their journals and set them `interrupted`; this runs the final pass for those and for any meeting
/// still `processing`, in the background through the speech service's P3 class, and then says once
/// "Recovered 1 meeting." with Open, when the open recovered at least one. A conversation Always-on heard that was cut
/// off gets its transcript the same way, after every meeting, and nobody is told (add-always-on D7, D8).
@MainActor final class MeetingRecovery {
    private let store: any MeetingStore
    private let postPass: MeetingPostPass
    private var announcedRecovery = false
    /// Shows the recovered notice for `count` meetings; Open selects `newestID`.
    private let announce: @MainActor (_ count: Int, _ newestID: String) -> Void

    init(
        store: any MeetingStore, postPass: MeetingPostPass,
        announce: @escaping @MainActor (_ count: Int, _ newestID: String) -> Void
    ) {
        self.store = store
        self.postPass = postPass
        self.announce = announce
    }

    /// Runs the waiting passes, meetings before conversations and each in creation order. Returns when they have all
    /// ended.
    func run() async {
        let recovered = await store.lastMeetingRecoveryBatch
        let waiting = (try? await store.meetingIDs(in: [.interrupted, .processing])) ?? []
        // One at a time: each pass queues behind any the coordinator already queued.
        for id in waiting {
            // The meetings are done here. Hours of conversations can wait, and the notice does not wait for them.
            if (try? await store.meeting(id: id))?.origin == .heard { announceOnce(recovered) }
            _ = await postPass.finished(id)
        }
        announceOnce(recovered)
    }

    private func announceOnce(_ recovered: MeetingRecoveryBatch?) {
        guard !announcedRecovery, let recovered else { return }
        announcedRecovery = true
        announce(recovered.count, recovered.newestID)
    }
}
