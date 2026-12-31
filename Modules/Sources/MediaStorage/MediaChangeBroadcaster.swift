import Foundation

/// Fans one sequence of values out to any number of `AsyncStream` consumers.
final class MediaChangeBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<MediaChange>.Continuation] = [:]

    func stream() -> AsyncStream<MediaChange> {
        AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let id = UUID()
            lock.withLock { continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { _ = self.continuations.removeValue(forKey: id) }
            }
        }
    }

    func publish(_ change: MediaChange) {
        let targets = lock.withLock { Array(continuations.values) }
        targets.forEach { $0.yield(change) }
    }
}
