import CoreMedia

/// The parts of an audio buffer's format that must not change within one file.
/// A recording keeps the format of its first audio buffer and skips buffers of any other.
struct RecordingAudioFormat: Equatable, Sendable {
    let formatID: AudioFormatID
    let sampleRate: Float64
    let channels: UInt32
    let bitsPerChannel: UInt32
    let flags: AudioFormatFlags

    init(formatID: AudioFormatID, sampleRate: Float64, channels: UInt32,
         bitsPerChannel: UInt32, flags: AudioFormatFlags) {
        self.formatID = formatID
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerChannel = bitsPerChannel
        self.flags = flags
    }

    init?(_ sampleBuffer: CMSampleBuffer) {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return nil }
        self.init(formatID: basic.mFormatID, sampleRate: basic.mSampleRate, channels: basic.mChannelsPerFrame,
                  bitsPerChannel: basic.mBitsPerChannel, flags: basic.mFormatFlags)
    }

    /// Whether a buffer of `format` may go into a recording whose first audio buffer had `first`.
    static func accepts(_ format: RecordingAudioFormat?, first: RecordingAudioFormat?) -> Bool {
        guard let format else { return false }
        return first == nil || format == first
    }
}
