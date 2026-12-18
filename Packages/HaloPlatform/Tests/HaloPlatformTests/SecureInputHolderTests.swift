import Foundation
import HaloPlatform
import Testing

#if !HALO_APP_STORE
    struct SecureInputHolderTests {
        @Test func present() {
            let users: [[String: Any]] = [
                ["kCGSSessionUserNameKey": "someone", "kCGSSessionSecureInputPID": NSNumber(value: 812)]
            ]
            #expect(SecureInputHolder.pid(from: users) == 812)
        }

        @Test func presentInALaterSession() {
            let users: [[String: Any]] = [["kCGSSessionOnConsoleKey": true], ["kCGSSessionSecureInputPID": 77]]
            #expect(SecureInputHolder.pid(from: users) == 77)
        }

        @Test func absent() {
            #expect(SecureInputHolder.pid(from: []) == nil)
            #expect(SecureInputHolder.pid(from: [["kCGSSessionUserNameKey": "someone"]]) == nil)
            #expect(SecureInputHolder.pid(from: [["kCGSSessionSecureInputPID": 0]]) == nil)
        }

        @Test func wrongType() {
            #expect(SecureInputHolder.pid(from: [["kCGSSessionSecureInputPID": "812"]]) == nil)
            #expect(SecureInputHolder.pid(from: [["kCGSSessionSecureInputPID": [812]]]) == nil)
        }
    }
#endif
