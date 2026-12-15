import Testing

@testable import HaloUI

/// The General pane's Updates rows and their copy (add-release-pipeline D6, OD7 defaults).
struct UpdateSettingsTests {
    @Test func buildsWithoutAnUpdaterShowNoUpdatesSection() {
        #expect(GeneralSettingsViewState(loginItem: .enabled).updates == nil)
    }

    @Test func updatesSectionCarriesTheChoiceAndOffline() {
        let state = GeneralSettingsViewState(
            loginItem: .enabled, updates: .init(automatic: true, offline: true))
        #expect(state.updates?.automatic == true)
        #expect(state.updates?.offline == true)
    }

    @Test func disclosureNamesTheDestinationAndWhatItSees() {
        #expect(UpdateCopy.disclosureBody.contains("GitHub"))
        #expect(UpdateCopy.disclosureBody.contains("IP address"))
        #expect(UpdateCopy.disclosureBody.contains("Offline"))
        #expect(UpdateCopy.destinationLine.contains("github.com"))
        let all = [
            UpdateCopy.disclosureTitle, UpdateCopy.disclosureBody, UpdateCopy.checkAutomatically, UpdateCopy.turnOff,
            UpdateCopy.toggleTitle, UpdateCopy.checkNowTitle, UpdateCopy.menuTitle, UpdateCopy.offlineLine,
        ]
        #expect(all.allSatisfy { !$0.contains("\u{2014}") })
    }
}
