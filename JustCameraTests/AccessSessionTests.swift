import Foundation
import Testing
@testable import Access
@testable import TestCamera

final class InMemoryAccessStorage: AccessStorage {
    var credentials: [ProfileID: PINCredential] = [:]
    var attemptState = PINAttemptState()

    func credential(for profile: ProfileID) -> PINCredential? { credentials[profile] }
    func setCredential(_ credential: PINCredential, for profile: ProfileID) throws { credentials[profile] = credential }
    func attempts() -> PINAttemptState { attemptState }
    func setAttempts(_ state: PINAttemptState) throws { attemptState = state }
}

@MainActor
struct AccessSessionTests {
    final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    }

    func makeSession(clock: Clock = Clock()) -> (AccessSession, InMemoryAccessStorage) {
        let storage = InMemoryAccessStorage()
        storage.credentials[.owner] = PINCredential.make(pin: "1111", iterations: 1_000)
        storage.credentials[.guest] = PINCredential.make(pin: "2222", iterations: 1_000)
        return (AccessSession(storage: storage, now: { clock.now }), storage)
    }

    @Test func startsLockedWithoutProfile() {
        let (session, _) = makeSession()
        #expect(session.isLocked)
        #expect(session.currentProfile == nil)
    }

    @Test func emptyStorageIsSeededWithLegacyHashes() {
        let storage = InMemoryAccessStorage()
        _ = AccessSession(storage: storage)
        #expect(storage.credentials[.owner] == PINCredential.seeds[.owner])
        #expect(storage.credentials[.guest] == PINCredential.seeds[.guest])
    }

    @Test func correctPinUnlocksMatchingProfile() async {
        let (session, _) = makeSession()
        #expect(await session.submit(pin: "2222") == .granted(.guest))
        #expect(session.currentProfile == .guest)
        session.lock()
        #expect(await session.submit(pin: "1111") == .granted(.owner))
        #expect(session.currentProfile == .owner)
    }

    @Test func wrongPinsAreThrottledAndSuccessResetsCounter() async {
        let clock = Clock()
        let (session, storage) = makeSession(clock: clock)
        for _ in 0..<PINAttemptPolicy.freeAttempts {
            #expect(await session.submit(pin: "0000") == .rejected)
        }
        let fifth = await session.submit(pin: "0000")
        #expect(fifth == .throttled(until: clock.now.addingTimeInterval(30)))
        // Even the right code waits.
        #expect(await session.submit(pin: "1111") == .throttled(until: clock.now.addingTimeInterval(30)))
        #expect(session.isLocked)
        clock.now.addTimeInterval(31)
        #expect(await session.submit(pin: "1111") == .granted(.owner))
        #expect(storage.attemptState == PINAttemptState())
    }

    @Test func autoLocksOnlyAfterDelayInBackground() async {
        let clock = Clock()
        let (session, _) = makeSession(clock: clock)
        _ = await session.submit(pin: "1111")
        session.noteEnteredBackground()
        clock.now.addTimeInterval(3)
        session.noteWillEnterForeground()
        #expect(session.currentProfile == .owner)
        session.noteEnteredBackground()
        clock.now.addTimeInterval(6)
        session.noteWillEnterForeground()
        #expect(session.isLocked)
    }

    @Test func observersSeeChangesUntilCancelled() async {
        let (session, _) = makeSession()
        var seen: [AccessSession.State] = []
        let token = session.observe { seen.append($0) }
        _ = await session.submit(pin: "1111")
        session.lock()
        token.cancel()
        _ = await session.submit(pin: "2222")
        #expect(seen == [.unlocked(.owner), .locked])
    }

    @Test func seedIsReplacedWithFreshSaltAfterUnlock() async {
        let storage = InMemoryAccessStorage()
        let seedLike = PINCredential.make(pin: "3333", iterations: 1_000)
        storage.credentials[.owner] = PINCredential(salt: PINCredential.seeds[.owner]!.salt,
                                                    hash: PINCredential.derive(pin: "3333",
                                                                               salt: PINCredential.seeds[.owner]!.salt,
                                                                               iterations: 1_000),
                                                    iterations: 1_000)
        storage.credentials[.guest] = seedLike
        let session = AccessSession(storage: storage)
        #expect(await session.submit(pin: "3333") == .granted(.owner))
        let replaced = storage.credentials[.owner]!
        #expect(!replaced.isSeed)
        #expect(replaced.matches("3333"))
    }
}
