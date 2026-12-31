import Foundation
import Testing
@testable import Access
@testable import TestCamera

struct PINCredentialTests {
    /// RFC 7914 §11 PBKDF2-HMAC-SHA256 vector (first 32 bytes). Proves `derive` is standard
    /// PBKDF2, so the seed hashes computed offline match what the app computes.
    @Test func deriveMatchesPBKDF2TestVector() {
        let derived = PINCredential.derive(pin: "passwd", salt: Data("salt".utf8), iterations: 1)
        #expect(derived == Data(hex: "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc"))
    }

    @Test func matchesOnlyTheHashedPin() {
        let credential = PINCredential.make(pin: "4321", iterations: 1_000)
        #expect(credential.matches("4321"))
        #expect(!credential.matches("4322"))
        #expect(!credential.matches(""))
        #expect(credential.salt.count == 16)
        #expect(!credential.isSeed)
    }

    @Test func saltsAreRandom() {
        #expect(PINCredential.make(pin: "1", iterations: 1).salt != PINCredential.make(pin: "1", iterations: 1).salt)
    }

    @Test func seedsExistForEveryProfileAndDiffer() {
        let seeds = ProfileID.allCases.compactMap { PINCredential.seeds[$0] }
        #expect(seeds.count == ProfileID.allCases.count)
        #expect(Set(seeds.map(\.hash)).count == seeds.count)
        #expect(seeds.allSatisfy { $0.isSeed && $0.hash.count == PINCredential.hashLength })
    }

    @Test func attemptPolicyGrowsAndCaps() {
        #expect(PINAttemptPolicy.delay(afterFailures: 4) == 0)
        #expect(PINAttemptPolicy.delay(afterFailures: 5) == 30)
        #expect(PINAttemptPolicy.delay(afterFailures: 6) == 60)
        #expect(PINAttemptPolicy.delay(afterFailures: 9) == 3600)
        #expect(PINAttemptPolicy.delay(afterFailures: 50) == 3600)
    }

    @Test func clockSetBackDoesNotSkipDelay() {
        let last = Date(timeIntervalSinceReferenceDate: 10_000)
        let state = PINAttemptState(failures: 5, lastFailure: last)
        #expect(PINAttemptPolicy.retryDate(for: state, now: last.addingTimeInterval(10)) == last.addingTimeInterval(30))
        #expect(PINAttemptPolicy.retryDate(for: state, now: last.addingTimeInterval(31)) == nil)
        let earlier = last.addingTimeInterval(-1000)
        #expect(PINAttemptPolicy.retryDate(for: state, now: earlier) == earlier.addingTimeInterval(30))
    }

    @Test func keychainStorageRoundTrips() throws {
        let storage = KeychainAccessStorage(service: "JustCamera.tests.\(UUID().uuidString)")
        defer { storage.removeAll() }
        #expect(storage.credential(for: .owner) == nil)
        let credential = PINCredential.make(pin: "9999", iterations: 1_000)
        try storage.setCredential(credential, for: .owner)
        #expect(storage.credential(for: .owner) == credential)
        try storage.setAttempts(PINAttemptState(failures: 2, lastFailure: Date(timeIntervalSinceReferenceDate: 5)))
        #expect(storage.attempts().failures == 2)
    }
}
