import Foundation
import Security

/// Stores PIN hashes and the failed-attempt counter in the Keychain, readable only
/// on this device after the first unlock (survives app reinstall, not device migration).
public final class KeychainAccessStorage: AccessStorage {
    private let service: String

    public init(service: String = "JustCamera.access") {
        self.service = service
    }

    public func credential(for profile: ProfileID) -> PINCredential? {
        read(account: "pin." + profile.rawValue)
    }

    public func setCredential(_ credential: PINCredential, for profile: ProfileID) throws {
        try write(credential, account: "pin." + profile.rawValue)
    }

    public func attempts() -> PINAttemptState {
        read(account: "attempts") ?? PINAttemptState()
    }

    public func setAttempts(_ state: PINAttemptState) throws {
        try write(state, account: "attempts")
    }

    /// Removes everything this storage wrote. Used by tests.
    func removeAll() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
    }

    private func baseQuery(account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: account]
    }

    private func read<Value: Decodable>(account: String) -> Value? {
        var query = baseQuery(account: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, account: String) throws {
        let data = try JSONEncoder().encode(value)
        let query = baseQuery(account: account)
        let update: [CFString: Any] = [kSecValueData: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData] = data
            add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
