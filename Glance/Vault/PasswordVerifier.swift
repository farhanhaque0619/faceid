import Foundation
import GlanceCore
import OpenDirectory

/// Checks a password against this Mac's directory service, the same source the
/// login window uses, so a typo is caught here instead of at the lock screen.
nonisolated enum PasswordVerifier {
    enum Result: Sendable { case correct, incorrect, unavailable(String) }

    /// Blocking; call off the main actor. One call is one attempt, so it runs only
    /// when the user enters a password, or once after an unlock to judge the
    /// password Glance just typed. Never in a loop.
    static func verify(_ password: SecretBuffer) -> Result {
        do {
            let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
            let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
            // Open Directory only accepts a String. It lives for this call.
            let text = password.withBytes { String(decoding: $0, as: UTF8.self) }
            try record.verifyPassword(text)
            return .correct
        } catch let error as NSError {
            let wrong = [kODErrorCredentialsInvalid.rawValue].contains(UInt32(truncatingIfNeeded: error.code))
            return wrong ? .incorrect : .unavailable(error.localizedDescription)
        }
    }
}
