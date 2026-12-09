import Foundation

/// Owns who is using the app: locked, or unlocked as a profile. Checks PINs against salted
/// hashes, throttles repeated failures and locks again after a while in the background.
@MainActor
final class AccessSession {
    enum State: Equatable {
        case locked
        case unlocked(ProfileID)
    }

    enum Attempt: Equatable {
        case granted(ProfileID)
        case rejected
        case throttled(until: Date)
    }

    private(set) var state: State = .locked {
        didSet {
            guard state != oldValue else { return }
            observers.values.forEach { $0(state) }
        }
    }

    /// Captured by every operation at its start. Nil while locked.
    var currentProfile: ProfileID? {
        if case .unlocked(let profile) = state { return profile }
        return nil
    }

    var isLocked: Bool { state == .locked }

    let autoLockDelay: TimeInterval
    private let storage: AccessStorage
    private let now: () -> Date
    private var backgroundedAt: Date?
    private var isChecking = false
    private var observers: [UUID: (State) -> Void] = [:]

    init(storage: AccessStorage, autoLockDelay: TimeInterval = 5, now: @escaping () -> Date = Date.init) {
        self.storage = storage
        self.autoLockDelay = autoLockDelay
        self.now = now
        seedCredentialsIfNeeded()
    }

    /// First launch after the update: store the hashes of the codes the app always used.
    private func seedCredentialsIfNeeded() {
        for profile in ProfileID.allCases where storage.credential(for: profile) == nil {
            guard let seed = PINCredential.seeds[profile] else { continue }
            try? storage.setCredential(seed, for: profile)
        }
    }

    /// When the next PIN may be tried, or nil if now.
    func retryDate() -> Date? {
        PINAttemptPolicy.retryDate(for: storage.attempts(), now: now())
    }

    /// Checks `pin` against every profile. Hashing runs off the main thread.
    func submit(pin: String) async -> Attempt {
        if let until = retryDate() { return .throttled(until: until) }
        guard !isChecking else { return .rejected }
        isChecking = true
        defer { isChecking = false }

        let candidates = ProfileID.allCases.compactMap { profile in
            storage.credential(for: profile).map { (profile, $0) }
        }
        let match = await Task.detached(priority: .userInitiated) {
            candidates.first { $0.1.matches(pin) }
        }.value

        guard let (profile, credential) = match else {
            var attempts = storage.attempts()
            attempts.failures += 1
            attempts.lastFailure = now()
            try? storage.setAttempts(attempts)
            if let until = PINAttemptPolicy.retryDate(for: attempts, now: now()) {
                return .throttled(until: until)
            }
            return .rejected
        }

        try? storage.setAttempts(PINAttemptState())
        if credential.isSeed {
            let fresh = await Task.detached(priority: .utility) { PINCredential.make(pin: pin) }.value
            try? storage.setCredential(fresh, for: profile)
        }
        backgroundedAt = nil
        state = .unlocked(profile)
        return .granted(profile)
    }

    func lock() {
        state = .locked
    }

    func noteEnteredBackground() {
        backgroundedAt = now()
    }

    /// Locks if the app stayed in the background longer than `autoLockDelay`.
    func noteWillEnterForeground() {
        guard let backgroundedAt else { return }
        self.backgroundedAt = nil
        if now().timeIntervalSince(backgroundedAt) > autoLockDelay {
            lock()
        }
    }

    /// Calls `handler` on every state change until the returned token is released or cancelled.
    func observe(_ handler: @escaping (State) -> Void) -> AccessObservation {
        let id = UUID()
        observers[id] = handler
        return AccessObservation { [weak self] in self?.observers[id] = nil }
    }
}

@MainActor
final class AccessObservation {
    private var cancelAction: (() -> Void)?

    init(cancel: @escaping () -> Void) {
        cancelAction = cancel
    }

    func cancel() {
        cancelAction?()
        cancelAction = nil
    }

    deinit {
        guard let action = cancelAction else { return }
        DispatchQueue.main.async { action() }
    }
}
