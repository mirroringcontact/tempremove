import CommonCrypto
import Foundation
import Security

/// A salted PBKDF2-HMAC-SHA256 hash of a PIN. The PIN itself is never stored.
public struct PINCredential: Codable, Equatable, Sendable {
    static let defaultIterations = 100_000
    static let hashLength = 32

    let salt: Data
    let hash: Data
    let iterations: Int

    /// Hashes `pin` with a fresh random salt.
    static func make(pin: String, iterations: Int = defaultIterations) -> PINCredential {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        if status != errSecSuccess {
            salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        }
        return PINCredential(salt: salt, hash: derive(pin: pin, salt: salt, iterations: iterations), iterations: iterations)
    }

    /// Slow on purpose (tens of milliseconds): call off the main thread.
    func matches(_ pin: String) -> Bool {
        let candidate = Self.derive(pin: pin, salt: salt, iterations: iterations)
        guard candidate.count == hash.count else { return false }
        // Constant-time comparison.
        return zip(candidate, hash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func derive(pin: String, salt: Data, iterations: Int) -> Data {
        let password = Array(pin.utf8).map { CChar(bitPattern: $0) }
        var derived = Data(count: hashLength)
        let result = derived.withUnsafeMutableBytes { derivedBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     password, password.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(iterations),
                                     derivedBytes.bindMemory(to: UInt8.self).baseAddress, hashLength)
            }
        }
        return result == kCCSuccess ? derived : Data()
    }
}

extension PINCredential {
    /// Hashes of the codes that were hard-coded before the migration, so the first launch after
    /// the update accepts exactly the same codes. The codes themselves are not in the source.
    /// After the first successful entry the credential is re-hashed with a per-device salt.
    static let seeds: [ProfileID: PINCredential] = [
        .owner: PINCredential(salt: Data(hex: "4f42975a0eb8d56db2d8b246a2612b79"),
                              hash: Data(hex: "246bd1d8e16b498bbc3414621bcff9a573af4703a83cd425d186ab5688b35445"),
                              iterations: defaultIterations),
        .guest: PINCredential(salt: Data(hex: "fbb3f6fc7930c39af2c8f48d09a177e8"),
                              hash: Data(hex: "c6ac01a792d22f1df434370c463144b5fa217cbc5b075490be0561e975fcaeda"),
                              iterations: defaultIterations)
    ]

    var isSeed: Bool { Self.seeds.values.contains { $0.salt == salt } }
}

extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        self.init(bytes)
    }
}
