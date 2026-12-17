import Foundation

/// Texts of the PIN screen that depend on time.
enum PINEntryPrompt {
    /// "Повторите через 42 с" under a minute, whole minutes rounded up above it.
    static func retryMessage(secondsLeft: TimeInterval) -> String {
        let seconds = max(1, Int(secondsLeft.rounded(.up)))
        guard seconds >= 60 else { return "Повторите через \(seconds) с" }
        return "Повторите через \(Int((Double(seconds) / 60).rounded(.up))) мин"
    }
}
