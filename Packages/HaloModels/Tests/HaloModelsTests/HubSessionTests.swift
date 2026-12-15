import Foundation
import Testing

@testable import HaloModels

/// The default Hub session sends no locale (update-legal-terms, audit round 10): the Privacy Policy says a model
/// download names Halo, its build and the system versions, not the user's preferred languages.
@Suite struct HubSessionTests {
    @Test func defaultSessionSendsNoPreferredLanguages() {
        let configuration = HubModelFileSource.uncachedConfiguration()
        let headers = configuration.httpAdditionalHeaders ?? [:]
        #expect(headers["Accept-Language"] as? String == "en")
        #expect(configuration.urlCache == nil)
    }
}
