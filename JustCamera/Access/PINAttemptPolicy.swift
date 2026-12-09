import Foundation

/// Growing delay after repeated wrong PINs. Four free tries, then 30 s, 1 min, 5 min,
/// 15 min and 1 hour for every further failure.
enum PINAttemptPolicy {
    static let freeAttempts = 4
    static let delays: [TimeInterval] = [30, 60, 300, 900, 3600]

    static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > freeAttempts else { return 0 }
        return delays[min(failures - freeAttempts - 1, delays.count - 1)]
    }

    /// When the next attempt is allowed, or nil if it is allowed now.
    /// A clock set back before the last failure restarts the full delay instead of skipping it.
    static func retryDate(for state: PINAttemptState, now: Date) -> Date? {
        let delay = delay(afterFailures: state.failures)
        guard delay > 0, let last = state.lastFailure else { return nil }
        let until = now < last ? now.addingTimeInterval(delay) : last.addingTimeInterval(delay)
        return until > now ? until : nil
    }
}
