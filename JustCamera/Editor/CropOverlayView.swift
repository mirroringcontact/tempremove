import Editing
import UIKit

// MARK: - Crop overlay (shared with the photo editor)

final class CropOverlayView: UIView, UIGestureRecognizerDelegate {
    var videoRect: CGRect = .zero {
        didSet { setNeedsDisplay() }
    }
    var aspectRatio: CGFloat?
    var onChange: (() -> Void)?
    /// The frame, normalized to `videoRect`; the picture is zoomed (`zoom`) and moved (`offset`, as a
    /// fraction of `videoRect`'s size) underneath it.
    private var frameN = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var zoom: CGFloat = 1
    private var offsetN = CGPoint.zero

    private enum Drag {
        case none, move, content
        case corner(Int) // 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
    }
    private var drag: Drag = .none
    private var startFrame: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.maximumNumberOfTouches = 1
        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(panContent(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.delegate = self
        addGestureRecognizer(twoFingerPan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pan.delegate = self
        pinch.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    /// The part of the media shown inside the frame.
    func normalizedCrop() -> CGRect {
        guard videoRect.width > 1, videoRect.height > 1 else { return frameN }
        let visible = CropGeometry.visibleRect(frame: frameRectInView(), zoom: zoom, offset: offsetInView(), media: videoRect)
        return CropGeometry.normalized(visible, in: videoRect).map(CropGeometry.sanitizedNormalized) ?? frameN
    }

    func setNormalizedCrop(_ value: CGRect) {
        frameN = CropGeometry.sanitizedNormalized(value)
        zoom = 1
        offsetN = .zero
        setNeedsDisplay()
        onChange?()
    }

    func setAspectRatioKeepingCenter(_ ratio: CGFloat) {
        aspectRatio = ratio
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let current = frameRectInView()
        let center = CGPoint(x: current.midX, y: current.midY)
        setFrameInView(CropGeometry.aspectRect(ratio: ratio, center: center, in: videoRect))
    }

    private func frameRectInView() -> CGRect { CropGeometry.viewRect(for: frameN, in: videoRect) }

    private func offsetInView() -> CGPoint {
        CGPoint(x: offsetN.x * videoRect.width, y: offsetN.y * videoRect.height)
    }

    /// Zoom and move of the picture under the frame, about the overlay's center (which is `videoRect`'s center).
    var contentTransform: CGAffineTransform {
        guard videoRect.width > 1, videoRect.height > 1 else { return .identity }
        let offset = offsetInView()
        return CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: offset.x, ty: offset.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private func setFrameInView(_ rect: CGRect) {
        guard let normalized = CropGeometry.normalized(rect, in: videoRect) else { return }
        frameN = normalized
        clampOffset()
        setNeedsDisplay()
        onChange?()
    }

    private func clampOffset() {
        let clamped = CropGeometry.clampedOffset(offsetInView(), zoom: zoom, frame: frameRectInView(), media: videoRect)
        offsetN = CGPoint(x: clamped.x / videoRect.width, y: clamped.y / videoRect.height)
    }

    override func draw(_ rect: CGRect) {
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let cropRect = frameRectInView()
        let outside = UIBezierPath(rect: bounds)
        outside.append(UIBezierPath(rect: cropRect))
        outside.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.55).setFill()
        outside.fill()

        let border = UIBezierPath(rect: cropRect)
        UIColor.white.setStroke()
        border.lineWidth = 1.5
        border.stroke()

        UIColor.white.withAlphaComponent(0.35).setStroke()
        let grid = UIBezierPath()
        grid.lineWidth = 0.75
        for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
            grid.move(to: CGPoint(x: cropRect.minX + cropRect.width * fraction, y: cropRect.minY))
            grid.addLine(to: CGPoint(x: cropRect.minX + cropRect.width * fraction, y: cropRect.maxY))
            grid.move(to: CGPoint(x: cropRect.minX, y: cropRect.minY + cropRect.height * fraction))
            grid.addLine(to: CGPoint(x: cropRect.maxX, y: cropRect.minY + cropRect.height * fraction))
        }
        grid.stroke()

        UIColor.white.setStroke()
        let corners = UIBezierPath()
        corners.lineWidth = 3
        let length: CGFloat = 18
        let points = [cropRect.origin,
                      CGPoint(x: cropRect.maxX, y: cropRect.minY),
                      CGPoint(x: cropRect.minX, y: cropRect.maxY),
                      CGPoint(x: cropRect.maxX, y: cropRect.maxY)]
        let signs: [(CGFloat, CGFloat)] = [(1, 1), (-1, 1), (1, -1), (-1, -1)]
        for (point, sign) in zip(points, signs) {
            corners.move(to: CGPoint(x: point.x + length * sign.0, y: point.y))
            corners.addLine(to: point)
            corners.addLine(to: CGPoint(x: point.x, y: point.y + length * sign.1))
        }
        corners.stroke()
    }

    /// Pinch zooms the picture under the frame, around the frame's center.
    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed, videoRect.width > 1, videoRect.height > 1 else { return }
        let newZoom = min(CropGeometry.maximumZoom, max(1, zoom * gesture.scale))
        let frame = frameRectInView()
        let offset = CropGeometry.offset(afterZoomFrom: zoom, to: newZoom, offset: offsetInView(),
                                         anchor: CGPoint(x: frame.midX, y: frame.midY), media: videoRect)
        zoom = newZoom
        offsetN = CGPoint(x: offset.x / videoRect.width, y: offset.y / videoRect.height)
        clampOffset()
        gesture.scale = 1
        setNeedsDisplay()
        onChange?()
    }

    /// Two fingers always move the picture under the frame.
    @objc private func panContent(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        moveContent(by: gesture.translation(in: self))
        gesture.setTranslation(.zero, in: self)
    }

    private func moveContent(by translation: CGPoint) {
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let offset = offsetInView()
        let moved = CGPoint(x: offset.x + translation.x, y: offset.y + translation.y)
        let clamped = CropGeometry.clampedOffset(moved, zoom: zoom, frame: frameRectInView(), media: videoRect)
        offsetN = CGPoint(x: clamped.x / videoRect.width, y: clamped.y / videoRect.height)
        setNeedsDisplay()
        onChange?()
    }

    /// One finger: corners resize the frame, inside moves it, outside moves the picture.
    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            startFrame = frameRectInView()
            let corners = CropGeometry.corners(of: startFrame)
            if let index = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 36 }) {
                drag = .corner(index)
            } else if startFrame.contains(point) {
                drag = .move
            } else {
                drag = .content
            }
        case .changed:
            let translation = gesture.translation(in: self)
            switch drag {
            case .none:
                break
            case .content:
                moveContent(by: translation)
                gesture.setTranslation(.zero, in: self)
            case .move:
                var moved = startFrame
                moved.origin.x += translation.x
                moved.origin.y += translation.y
                setFrameInView(CropGeometry.clamped(moved, to: videoRect))
            case .corner(let index):
                setFrameInView(CropGeometry.resized(startFrame, corner: index, translation: translation,
                                                    aspectRatio: aspectRatio, in: videoRect))
            }
        default:
            drag = .none
        }
    }
}
