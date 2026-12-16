// `insbench layouts` (add-dictation design.md D16, task 6.3). Prints the Command-V key code of
// every installed keyboard layout as `<input source id> <keycode or none>`, without selecting
// any layout. These are facts of the installed layouts, never keys the user pressed.

import Foundation
import HaloPlatform

@MainActor
func runLayouts() -> Never {
    for id in PasteKeyResolver.installedLayoutIDs().sorted() {
        let keyCode = PasteKeyResolver.keyCode(inputSourceID: id).map(String.init) ?? "none"
        print("\(id) \(keyCode)")
    }
    exit(0)
}
