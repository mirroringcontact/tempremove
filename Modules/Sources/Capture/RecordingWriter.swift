import AVFoundation
import CoreImage

/// One `AVAssetWriter` with its inputs, configured the way every recording (and the prewarm) uses it.
/// Unchecked: `RecordingPipeline` appends and finishes on one queue only.
struct RecordingWriter: @unchecked Sendable {
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor

    /// Builds the writer for the first frame and starts it at `startTime`. Creating it and starting the encoder
    /// can take tens of milliseconds, so callers run it outside the writer queue.
    static func make(url: URL, videoBuffer: CMSampleBuffer, viewAspect: CGFloat, rotationRadians: CGFloat,
                     levelBand: Bool, startTime: CMTime) throws -> RecordingWriter {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        guard let format = CMSampleBufferGetFormatDescription(videoBuffer) else { throw AVError(.invalidSourceMedia) }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let size = RecordingFrameSize(sourceWidth: dimensions.width, sourceHeight: dimensions.height,
                                      rotationRadians: rotationRadians, viewAspect: viewAspect,
                                      levelBand: levelBand)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 36_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 44_100,
            AVEncoderBitRateKey: 128_000
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true

        if writer.canAdd(videoInput) { writer.add(videoInput) }
        if writer.canAdd(audioInput) { writer.add(audioInput) }
        // Starting a session on a writer that did not start raises an exception.
        guard writer.startWriting() else { throw writer.error ?? AVError(.unknown) }
        writer.startSession(atSourceTime: startTime)
        return RecordingWriter(writer: writer, videoInput: videoInput, audioInput: audioInput, adaptor: adaptor)
    }

    /// Rotates the camera frame and cuts the centre of it into `destination`. `region` is the size, in turned
    /// camera pixels, of the part to keep (the 16:9 frame or the upright band); it is scaled to fill the
    /// destination, which matters when the phone turns between landscape and upright mid-recording.
    /// Without it the frame keeps native scale. Core Image uses a bottom-left origin.
    static func render(_ source: CVPixelBuffer, into destination: CVPixelBuffer,
                       rotationRadians radians: CGFloat, region: CGSize? = nil, context: CIContext) {
        let target = CGSize(width: CVPixelBufferGetWidth(destination), height: CVPixelBufferGetHeight(destination))
        let image = CIImage(cvPixelBuffer: source)
        let scale = region.map { max(target.width / max($0.width, 1), target.height / max($0.height, 1)) } ?? 1
        let transform = CGAffineTransform(translationX: target.width / 2, y: target.height / 2)
            .scaledBy(x: scale, y: scale)
            .rotated(by: radians)
            .translatedBy(x: -image.extent.midX, y: -image.extent.midY)
        let frame = image.transformed(by: transform).cropped(to: CGRect(origin: .zero, size: target))
        context.render(frame, to: destination)
    }
}
