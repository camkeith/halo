import HaloUI

/// A learning or Teach Halo notice for the bar or the island, with what its Undo or Add does (add-personalization
/// D12, D13, D17). A notice without an action only states a fact.
struct PersonalNotice {
    let notice: FloatingBarNotice
    let action: (@MainActor () -> Void)?

    init(_ notice: FloatingBarNotice, action: (@MainActor () -> Void)? = nil) {
        self.notice = notice
        self.action = action
    }
}
