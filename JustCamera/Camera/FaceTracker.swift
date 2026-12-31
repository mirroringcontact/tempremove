import CoreImage
import CoreVideo
import Vision

/// Finds faces in camera frames on its own queue (never the frame queue) and keeps the latest skin mask.
/// `submit` is cheap: it returns at once while a search is still running.
final class FaceTracker: @unchecked Sendable {
    /// How long the last mask stays valid after a face was last seen.
    private static let holdTime: TimeInterval = 0.5
    /// Long side of the picture that is searched; the mask is made at this size and stretched later.
    private static let searchSide: CGFloat = 512

    private let queue = DispatchQueue(label: "camera.face.queue", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var isBusy = false
    private var mask: CIImage?
    private var lastSeen = Date.distantPast

    /// White where the skin is to be smoothed, black elsewhere; in camera-frame pixels,
    /// covering the whole frame. Nil when no face was seen lately.
    var currentMask: CIImage? {
        lock.withLock {
            guard Date().timeIntervalSince(lastSeen) < Self.holdTime else { return nil }
            return mask
        }
    }

    func reset() {
        lock.withLock {
            mask = nil
            lastSeen = .distantPast
        }
    }

    /// Looks for faces in `source` turned by `rotationRadians` (so the faces are upright for Vision).
    /// Called on the frame queue.
    func submit(_ source: CVPixelBuffer, rotationRadians: CGFloat) {
        let started: Bool = lock.withLock {
            guard !isBusy else { return false }
            isBusy = true
            return true
        }
        guard started else { return }

        let image = CIImage(cvPixelBuffer: source)
        let swapsAxes = abs(Int((rotationRadians / (.pi / 2)).rounded())) % 2 == 1
        let orientedWidth = swapsAxes ? image.extent.height : image.extent.width
        let orientedHeight = swapsAxes ? image.extent.width : image.extent.height
        let scale = min(1, Self.searchSide / max(orientedWidth, orientedHeight))
        let width = max(2, Int((orientedWidth * scale).rounded()))
        let height = max(2, Int((orientedHeight * scale).rounded()))
        // Source pixels → searched picture. Applied in this order: centre, rotate, scale, move to the middle.
        let transform = CGAffineTransform(translationX: CGFloat(width) / 2, y: CGFloat(height) / 2)
            .scaledBy(x: scale, y: scale)
            .rotated(by: rotationRadians)
            .translatedBy(x: -image.extent.midX, y: -image.extent.midY)

        var small: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &small) == kCVReturnSuccess, let small else {
            lock.withLock { isBusy = false }
            return
        }
        context.render(image.transformed(by: transform).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)),
                       to: small)
        let sourceExtent = image.extent
        nonisolated(unsafe) let searched = small

        queue.async { [self] in
            let found = makeMask(from: searched, size: CGSize(width: width, height: height),
                                 toSource: transform.inverted(), sourceExtent: sourceExtent)
            lock.withLock {
                isBusy = false
                guard let found else { return }
                mask = found
                lastSeen = Date()
            }
        }
    }

    /// The skin mask for every face in `buffer`, stretched to the camera frame; nil if there is no face.
    private func makeMask(from buffer: CVPixelBuffer, size: CGSize,
                          toSource: CGAffineTransform, sourceExtent: CGRect) -> CIImage? {
        let request = VNDetectFaceLandmarksRequest()
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([request])
        } catch {
            return nil
        }
        let faces = (request.results ?? []).filter { $0.landmarks?.faceContour != nil }
        guard !faces.isEmpty,
              let drawing = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        drawing.setFillColor(gray: 0, alpha: 1)
        drawing.fill(CGRect(origin: .zero, size: size))
        for face in faces {
            Self.draw(face, size: size, in: drawing)
        }
        guard let picture = drawing.makeImage() else { return nil }

        // Soften the edge at the small size; stretching it up softens it further.
        let feather = size.width * 0.012
        let softened = CIImage(cgImage: picture).clampedToExtent().applyingGaussianBlur(sigma: feather)
            .cropped(to: CGRect(origin: .zero, size: size))
        var stored: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        guard CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &stored) == kCVReturnSuccess, let stored else { return nil }
        context.render(softened, to: stored)
        return CIImage(cvPixelBuffer: stored).transformed(by: toSource).cropped(to: sourceExtent)
    }

    /// Face skin in white; eyes, brows and lips cut out in black.
    private static func draw(_ face: VNFaceObservation, size: CGSize, in drawing: CGContext) {
        guard let landmarks = face.landmarks, let contour = landmarks.faceContour else { return }
        let jaw = contour.pointsInImage(imageSize: size)
        guard jaw.count >= 3, let first = jaw.first, let last = jaw.last else { return }
        let faceHeight = face.boundingBox.height * size.height

        // Jaw from ear to ear, closed over the forehead by half an ellipse.
        let path = CGMutablePath()
        path.addLines(between: jaw)
        let center = CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
        let halfWidth = abs(last.x - first.x) / 2
        let direction: CGFloat = last.x >= first.x ? 1 : -1
        let steps = 16
        for step in 1..<steps {
            let angle = CGFloat(step) / CGFloat(steps) * .pi
            path.addLine(to: CGPoint(x: center.x + direction * halfWidth * cos(angle),
                                     y: center.y + faceHeight * 0.55 * sin(angle)))
        }
        path.closeSubpath()
        drawing.setFillColor(gray: 1, alpha: 1)
        drawing.addPath(path)
        drawing.fillPath()

        drawing.setFillColor(gray: 0, alpha: 1)
        drawing.setStrokeColor(gray: 0, alpha: 1)
        for region in [landmarks.leftEye, landmarks.rightEye] {
            if let polygon = region?.pointsInImage(imageSize: size) {
                fill(polygon, scaledBy: 1.5, in: drawing)
            }
        }
        for region in [landmarks.leftEyebrow, landmarks.rightEyebrow] {
            if let line = region?.pointsInImage(imageSize: size), line.count > 1 {
                drawing.setLineWidth(faceHeight * 0.07)
                drawing.setLineCap(.round)
                drawing.addLines(between: line)
                drawing.strokePath()
            }
        }
        if let lips = landmarks.outerLips?.pointsInImage(imageSize: size) {
            fill(lips, scaledBy: 1.25, in: drawing)
        }
    }

    private static func fill(_ points: [CGPoint], scaledBy factor: CGFloat, in drawing: CGContext) {
        guard points.count > 2 else { return }
        let middle = CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                             y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
        let grown = points.map {
            CGPoint(x: middle.x + ($0.x - middle.x) * factor, y: middle.y + ($0.y - middle.y) * factor)
        }
        drawing.addLines(between: grown)
        drawing.closePath()
        drawing.fillPath()
    }
}
