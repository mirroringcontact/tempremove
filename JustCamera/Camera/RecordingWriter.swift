import AVFoundation
import CoreImage

/// One `AVAssetWriter` with its inputs, configured the way every recording (and the prewarm) uses it.
struct RecordingWriter {
    /// A movie fragment is written this often, so a crash or kill loses at most this much video.
    static let fragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)

    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor

    /// Builds the writer for the first frame. Creating it and starting the encoder can take
    /// tens of milliseconds, so callers run it outside the writer queue.
    static func make(url: URL, videoBuffer: CMSampleBuffer,
                     previewAspect: CGFloat, rotationRadians: CGFloat) -> RecordingWriter? {
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            writer.movieFragmentInterval = fragmentInterval

            guard let format = CMSampleBufferGetFormatDescription(videoBuffer) else { return nil }
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            let size = RecordingFrameSize(sourceWidth: dimensions.width, sourceHeight: dimensions.height,
                                          rotationRadians: rotationRadians, previewAspect: previewAspect)

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: size.width,
                AVVideoHeightKey: size.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 12_000_000,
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
            return RecordingWriter(writer: writer, videoInput: videoInput, audioInput: audioInput, adaptor: adaptor)
        } catch {
            #if DEBUG
            print("Writer setup error: \(error)")
            #endif
            return nil
        }
    }

    /// Rotates and scales the camera frame to fill `destination`. Core Image uses a bottom-left origin.
    static func render(_ source: CVPixelBuffer, into destination: CVPixelBuffer,
                       rotationRadians radians: CGFloat, context: CIContext) {
        let target = CGSize(width: CVPixelBufferGetWidth(destination), height: CVPixelBufferGetHeight(destination))
        let image = CIImage(cvPixelBuffer: source)
        let rotation = CGAffineTransform(rotationAngle: radians)
        let required = CGRect(origin: .zero, size: target).applying(rotation.inverted()).size
        let scale = max(required.width / image.extent.width, required.height / image.extent.height)
        let transform = CGAffineTransform(translationX: target.width / 2, y: target.height / 2)
            .rotated(by: radians)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -image.extent.midX, y: -image.extent.midY)
        let frame = image.transformed(by: transform).cropped(to: CGRect(origin: .zero, size: target))
        context.render(frame, to: destination)
    }
}
