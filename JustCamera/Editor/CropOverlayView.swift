import UIKit

// MARK: - Crop overlay (shared with the photo editor)

final class CropOverlayView: UIView {
    var videoRect: CGRect = .zero {
        didSet { setNeedsDisplay() }
    }
    var aspectRatio: CGFloat?
    var onChange: (() -> Void)?
    private var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    private enum Drag {
        case none, move
        case corner(Int) // 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
    }
    private var drag: Drag = .none
    private var startCropRect: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func normalizedCrop() -> CGRect { crop }

    func setNormalizedCrop(_ value: CGRect) {
        crop = CropGeometry.sanitizedNormalized(value)
        setNeedsDisplay()
        onChange?()
    }

    func setAspectRatioKeepingCenter(_ ratio: CGFloat) {
        aspectRatio = ratio
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let current = cropRectInView()
        let center = CGPoint(x: current.midX, y: current.midY)
        setCropRectInView(CropGeometry.aspectRect(ratio: ratio, center: center, in: videoRect))
    }

    private func cropRectInView() -> CGRect {
        CropGeometry.viewRect(for: crop, in: videoRect)
    }

    private func setCropRectInView(_ rect: CGRect) {
        guard let normalized = CropGeometry.normalized(rect, in: videoRect) else { return }
        crop = normalized
        setNeedsDisplay()
        onChange?()
    }

    override func draw(_ rect: CGRect) {
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let cropRect = cropRectInView()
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

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            startCropRect = cropRectInView()
            let corners = CropGeometry.corners(of: startCropRect)
            if let index = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 36 }) {
                drag = .corner(index)
            } else if startCropRect.contains(point) {
                drag = .move
            } else {
                drag = .none
            }
        case .changed:
            let translation = gesture.translation(in: self)
            switch drag {
            case .none:
                break
            case .move:
                var moved = startCropRect
                moved.origin.x += translation.x
                moved.origin.y += translation.y
                setCropRectInView(CropGeometry.clamped(moved, to: videoRect))
            case .corner(let index):
                setCropRectInView(CropGeometry.resized(startCropRect, corner: index, translation: translation,
                                                       aspectRatio: aspectRatio, in: videoRect))
            }
        default:
            drag = .none
        }
    }
}
