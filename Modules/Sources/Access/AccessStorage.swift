import Foundation

/// Persistent state of `AccessSession`. The live implementation is `KeychainAccessStorage`;
/// tests use an in-memory one.
public protocol AccessStorage: AnyObject {
    func credential(for profile: ProfileID) -> PINCredential?
    func setCredential(_ credential: PINCredential, for profile: ProfileID) throws
    func attempts() -> PINAttemptState
    func setAttempts(_ state: PINAttemptState) throws
}

/// Failed PIN entries since the last success.
public struct PINAttemptState: Codable, Equatable, Sendable {
    var failures: Int = 0
    var lastFailure: Date?
}
