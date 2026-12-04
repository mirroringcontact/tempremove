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
        crop = CGRect(x: min(1, max(0, value.minX)), y: min(1, max(0, value.minY)),
                      width: min(1, max(0.05, value.width)), height: min(1, max(0.05, value.height)))
        setNeedsDisplay()
        onChange?()
    }

    func setAspectRatioKeepingCenter(_ ratio: CGFloat) {
        aspectRatio = ratio
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let current = cropRectInView()
        let center = CGPoint(x: current.midX, y: current.midY)
        var width = videoRect.width
        var height = width / ratio
        if height > videoRect.height {
            height = videoRect.height
            width = height * ratio
        }
        let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        setCropRectInView(clamped(rect))
    }

    private func cropRectInView() -> CGRect {
        CGRect(x: videoRect.minX + crop.minX * videoRect.width,
               y: videoRect.minY + crop.minY * videoRect.height,
               width: crop.width * videoRect.width,
               height: crop.height * videoRect.height)
    }

    private func setCropRectInView(_ rect: CGRect) {
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        crop = CGRect(x: (rect.minX - videoRect.minX) / videoRect.width,
                      y: (rect.minY - videoRect.minY) / videoRect.height,
                      width: rect.width / videoRect.width,
                      height: rect.height / videoRect.height)
        setNeedsDisplay()
        onChange?()
    }

    private func clamped(_ rect: CGRect) -> CGRect {
        var result = rect
        result.size.width = min(result.width, videoRect.width)
        result.size.height = min(result.height, videoRect.height)
        result.origin.x = min(max(result.minX, videoRect.minX), videoRect.maxX - result.width)
        result.origin.y = min(max(result.minY, videoRect.minY), videoRect.maxY - result.height)
        return result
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
            let corners = [startCropRect.origin,
                           CGPoint(x: startCropRect.maxX, y: startCropRect.minY),
                           CGPoint(x: startCropRect.minX, y: startCropRect.maxY),
                           CGPoint(x: startCropRect.maxX, y: startCropRect.maxY)]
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
                setCropRectInView(clamped(moved))
            case .corner(let index):
                setCropRectInView(resized(corner: index, translation: translation))
            }
        default:
            drag = .none
        }
    }

    private func resized(corner: Int, translation: CGPoint) -> CGRect {
        let start = startCropRect
        let anchor: CGPoint
        var cornerPoint: CGPoint
        switch corner {
        case 0:
            anchor = CGPoint(x: start.maxX, y: start.maxY)
            cornerPoint = start.origin
        case 1:
            anchor = CGPoint(x: start.minX, y: start.maxY)
            cornerPoint = CGPoint(x: start.maxX, y: start.minY)
        case 2:
            anchor = CGPoint(x: start.maxX, y: start.minY)
            cornerPoint = CGPoint(x: start.minX, y: start.maxY)
        default:
            anchor = start.origin
            cornerPoint = CGPoint(x: start.maxX, y: start.maxY)
        }
        cornerPoint.x += translation.x
        cornerPoint.y += translation.y
        var width = max(50, abs(cornerPoint.x - anchor.x))
        var height = max(50, abs(cornerPoint.y - anchor.y))
        if let ratio = aspectRatio, ratio > 0 {
            if width / ratio > height {
                height = width / ratio
            } else {
                width = height * ratio
            }
            let scale = min(1, videoRect.width / width, videoRect.height / height)
            width *= scale
            height *= scale
        } else {
            width = min(width, videoRect.width)
            height = min(height, videoRect.height)
        }
        let originX = cornerPoint.x < anchor.x ? anchor.x - width : anchor.x
        let originY = cornerPoint.y < anchor.y ? anchor.y - height : anchor.y
        return clamped(CGRect(x: originX, y: originY, width: width, height: height))
    }
}
