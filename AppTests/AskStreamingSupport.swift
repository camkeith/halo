@testable import Halo

/// Most fake services keep no prompt, so a removal tells them nothing. Only the tests have this default: without its own
/// `textRemoved` the app's service would not compile.
extension AskStreamingService {
    func textRemoved(count: Int) async {}
}
