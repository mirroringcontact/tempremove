import AVFoundation

/// Hands live camera frames to the TV renderer. Called on the video output queue; the main
/// thread switches it on and off without waiting for that queue.
public final class CameraFrameSink: @unchecked Sendable {
    private let lock = NSLock()
    private weak var renderer: AVSampleBufferVideoRenderer?
    private var isPaused = false

    public init() {}

    public func setRenderer(_ renderer: AVSampleBufferVideoRenderer?) {
        lock.withLock { self.renderer = renderer }
    }

    /// Paused while the TV shows library media.
    public func setPaused(_ paused: Bool) {
        lock.withLock { isPaused = paused }
    }

    public func enqueue(_ sampleBuffer: CMSampleBuffer) {
        let target: AVSampleBufferVideoRenderer? = lock.withLock { isPaused ? nil : renderer }
        guard let target else { return }
        if target.requiresFlushToResumeDecoding { target.flush() }
        if target.isReadyForMoreMediaData { target.enqueue(sampleBuffer) }
    }
}
