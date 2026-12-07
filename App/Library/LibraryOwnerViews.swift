import HaloUI
import SwiftUI

/// The main window's owner seam (design.md D3, D18): another change returns its view for an item or a section root
/// here, so HaloUI never imports its types. Nil keeps the built-in view. Nothing in this change owns one.
enum LibraryOwnerViews {
    static func make() -> @MainActor (LibraryItemRef) -> AnyView? {
        { _ in nil }
    }
}
