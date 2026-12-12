import Foundation
import HaloData

/// Meetings a crash or a quit left without a final transcript (add-meeting-capture D6, D11). `LocalStore.open()`
/// already closed their journals and set them `interrupted`; this runs the final pass for those and for any meeting
/// still `processing`, in the background through the speech service's P3 class, and then says once
/// "Recovered 1 meeting." with Open, when the open recovered at least one.
@MainActor final class MeetingRecovery {
    private let store: any MeetingStore
    private let postPass: MeetingPostPass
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

    /// Runs the waiting passes in creation order. Returns when they have all ended.
    func run() async {
        let recovered = await store.lastMeetingRecoveryCount
        let interrupted = (try? await store.meetingIDs(in: [.interrupted])) ?? []
        let waiting = (try? await store.meetingIDs(in: [.interrupted, .processing])) ?? []
        // One at a time: each pass queues behind any the coordinator already queued.
        for id in waiting { _ = await postPass.finished(id) }
        guard recovered > 0, let newest = interrupted.last else { return }
        announce(recovered, newest)
    }
}
