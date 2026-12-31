import AVFoundation
import CoreImage

/// Live filter: smooths the skin of faces in camera frames. The skin inside the face mask is blurred
/// (eyes, brows and lips stay sharp); other frames pass through untouched. The result goes to the preview,
/// the TV and the recording, so all three show the same picture. `process` runs on the video output queue;
/// the rest is thread-safe.
public final class SkinSmoother: @unchecked Sendable {
    /// How much of the blurred picture is mixed into the masked, even skin (0…1).
    private static let strength: CGFloat = 0.85
    /// Blur radius as a share of the frame height.
    private static let blurShare: CGFloat = 0.0015
    /// Gain of the edge map: higher keeps more edges sharp.
    private static let edgeGain: CGFloat = 6
    /// Blur applied to the small picture before edges are found, in its pixels; higher ignores fine skin texture.
    private static let edgeBlur: CGFloat = 1.5
    /// Scale of the picture the weight map is made at.
    private static let mapScale: CGFloat = 0.25

    /// 1 for skin-coloured pixels (YCbCr, BT.601), 0 elsewhere, soft near the limits.
    /// Never changed after creation: `process` works on a copy.
    nonisolated(unsafe) private static let skinColor: CIFilter? = {
        let size = 32
        var data = [Float](repeating: 0, count: size * size * size * 4)
        func ramp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
            let fade: Float = 10
            if v < lo - fade || v > hi + fade { return 0 }
            if v < lo { return (v - (lo - fade)) / fade }
            if v > hi { return ((hi + fade) - v) / fade }
            return 1
        }
        var i = 0
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let rr = Float(r) / Float(size - 1) * 255
                    let gg = Float(g) / Float(size - 1) * 255
                    let bb = Float(b) / Float(size - 1) * 255
                    let cb = 128 - 0.168736 * rr - 0.331264 * gg + 0.5 * bb
                    let cr = 128 + 0.5 * rr - 0.418688 * gg - 0.081312 * bb
                    let skin = ramp(cb, 77, 127) * ramp(cr, 133, 173)
                    data[i] = skin; data[i + 1] = skin; data[i + 2] = skin; data[i + 3] = 1
                    i += 4
                }
            }
        }
        let cube = data.withUnsafeBufferPointer { Data(buffer: $0) }
        let filter = CIFilter(name: "CIColorCubeWithColorSpace")
        filter?.setValue(size, forKey: "inputCubeDimension")
        filter?.setValue(cube, forKey: "inputCubeData")
        filter?.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
        return filter
    }()

    /// Receives frames for the on-screen copy of the preview while the filter is on.
    public let previewFrames = CameraFrameSink()

    private let tracker = FaceTracker()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var enabled = false
    private var rotationRadians: CGFloat = 0
    // Frame queue only.
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    public init() {}

    public var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set {
            lock.withLock { enabled = newValue }
            tracker.reset()
        }
    }

    /// Same angle as the recording gets: degrees between the camera frame and the upright picture.
    public func setRotation(degrees: CGFloat) {
        lock.withLock { rotationRadians = -degrees * .pi / 180 }
    }

    /// The frame to show and record: smoothed skin, or `sampleBuffer` itself when the filter is off,
    /// no face is in view or rendering fails.
    public func process(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer {
        let (isOn, radians) = lock.withLock { (enabled, rotationRadians) }
        guard isOn, let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return sampleBuffer }
        tracker.submit(source, rotationRadians: radians)
        guard let mask = tracker.currentMask, let destination = makeBuffer(like: source) else { return sampleBuffer }

        let image = CIImage(cvPixelBuffer: source)
        let sigma = max(image.extent.height * Self.blurShare, 1.5)
        let blurred = image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: image.extent)

        // Weight map at a small size: face × skin colour × no edges, times strength.
        let down = CGAffineTransform(scaleX: Self.mapScale, y: Self.mapScale)
        let small = image.transformed(by: down)
        let smooth = small.clampedToExtent().applyingGaussianBlur(sigma: Self.edgeBlur).cropped(to: small.extent)
        let gain = Self.edgeGain / 3
        let flat = smooth.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 1.0])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gain, y: gain, z: gain, w: 0),
                "inputGVector": CIVector(x: gain, y: gain, z: gain, w: 0),
                "inputBVector": CIVector(x: gain, y: gain, z: gain, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
            ])
            .applyingFilter("CIColorInvert")
        var weight = mask.transformed(by: down).cropped(to: small.extent)
        if let cube = Self.skinColor?.copy() as? CIFilter {
            cube.setValue(small, forKey: kCIInputImageKey)
            if let skin = cube.outputImage {
                weight = skin.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: weight])
            }
        }
        weight = flat.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: weight])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: Self.strength, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: Self.strength, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: Self.strength, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
            .transformed(by: CGAffineTransform(scaleX: 1 / Self.mapScale, y: 1 / Self.mapScale))
            .cropped(to: image.extent)
        let result = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: weight
        ]).cropped(to: image.extent)
        context.render(result, to: destination)
        return Self.wrap(destination, timing: sampleBuffer) ?? sampleBuffer
    }

    private func makeBuffer(like source: CVPixelBuffer) -> CVPixelBuffer? {
        let size = CGSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        if pool == nil || poolSize != size {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
            pool = newPool
            poolSize = size
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }

    /// A sample buffer around `pixels` with the time of `timing`.
    private static func wrap(_ pixels: CVPixelBuffer, timing original: CMSampleBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(original, at: 0, timingInfoOut: &timing) == noErr else { return nil }
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &result) == noErr else { return nil }
        return result
    }
}
