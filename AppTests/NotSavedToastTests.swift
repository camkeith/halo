import HaloUI
import Testing

@testable import Halo

/// QA RES-2: a dictation whose words could not be written says so in a toast, and how to get the words.
@Suite @MainActor struct NotSavedToastTests {
    @Test func outOfSpaceSaysWhyAndHowToGetTheWords() {
        let toast = AppDelegate.notSavedToast(id: "a1", outOfSpace: true)
        #expect(toast.title == "Your Mac is out of space. Not saved to Dictations.")
        #expect(toast.detail == "Use Paste Last Transcript.")
        #expect(toast.role == .error)
        #expect(toast.tier == .p1)
        #expect(toast.key == "dictation.notSaved.a1")
        #expect(toast.primary == nil)
    }

    @Test func otherFailuresSayOnlyThatItWasNotSaved() {
        let toast = AppDelegate.notSavedToast(id: "b2", outOfSpace: false)
        #expect(toast.title == "Couldn't save to Dictations.")
        #expect(toast.detail == "Use Paste Last Transcript.")
    }
}
