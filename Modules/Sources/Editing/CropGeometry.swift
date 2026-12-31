import CoreGraphics

/// Pure crop math used by `CropOverlayView`. `crop` values are normalized (0...1)
/// to the media rect; view-space values are in the overlay's coordinates.
public enum CropGeometry {
    static let minimumNormalizedSide: CGFloat = 0.05
    static let minimumViewSide: CGFloat = 50

    /// Clamps a normalized crop the way `setNormalizedCrop` always did.
    public static func sanitizedNormalized(_ value: CGRect) -> CGRect {
        CGRect(x: min(1, max(0, value.minX)), y: min(1, max(0, value.minY)),
               width: min(1, max(minimumNormalizedSide, value.width)),
               height: min(1, max(minimumNormalizedSide, value.height)))
    }

    public static func viewRect(for crop: CGRect, in media: CGRect) -> CGRect {
        CGRect(x: media.minX + crop.minX * media.width,
               y: media.minY + crop.minY * media.height,
               width: crop.width * media.width,
               height: crop.height * media.height)
    }

    /// Inverse of `viewRect`. Returns nil while the media rect is not laid out yet.
    public static func normalized(_ rect: CGRect, in media: CGRect) -> CGRect? {
        guard media.width > 1, media.height > 1 else { return nil }
        return CGRect(x: (rect.minX - media.minX) / media.width,
                      y: (rect.minY - media.minY) / media.height,
                      width: rect.width / media.width,
                      height: rect.height / media.height)
    }

    /// Shrinks `rect` to fit `media`, then slides it inside.
    public static func clamped(_ rect: CGRect, to media: CGRect) -> CGRect {
        var result = rect
        result.size.width = min(result.width, media.width)
        result.size.height = min(result.height, media.height)
        result.origin.x = min(max(result.minX, media.minX), media.maxX - result.width)
        result.origin.y = min(max(result.minY, media.minY), media.maxY - result.height)
        return result
    }

    /// The device screen's aspect ratio (long side / short side), turned to match the media:
    /// landscape for landscape or square media, portrait for portrait media.
    public static func screenRatio(screen: CGSize, matching media: CGSize) -> CGFloat {
        let long = max(screen.width, screen.height)
        let short = min(screen.width, screen.height)
        guard short > 0 else { return 1 }
        return media.height > media.width ? short / long : long / short
    }

    /// Largest rect with `ratio` that fits `media`, centered on `center`, clamped inside.
    public static func aspectRect(ratio: CGFloat, center: CGPoint, in media: CGRect) -> CGRect {
        var width = media.width
        var height = width / ratio
        if height > media.height {
            height = media.height
            width = height * ratio
        }
        let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        return clamped(rect, to: media)
    }

    public static let maximumZoom: CGFloat = 8

    /// Keeps the zoomed media (`media` scaled by `zoom` about its center, then moved by `offset`) covering `frame`.
    public static func clampedOffset(_ offset: CGPoint, zoom: CGFloat, frame: CGRect, media: CGRect) -> CGPoint {
        let halfWidth = zoom * media.width / 2
        let halfHeight = zoom * media.height / 2
        let lowX = frame.maxX - media.midX - halfWidth, highX = frame.minX - media.midX + halfWidth
        let lowY = frame.maxY - media.midY - halfHeight, highY = frame.minY - media.midY + halfHeight
        return CGPoint(x: min(max(offset.x, min(lowX, highX)), max(lowX, highX)),
                       y: min(max(offset.y, min(lowY, highY)), max(lowY, highY)))
    }

    /// The part of the media (view space) that shows inside `frame` when zoomed by `zoom` and moved by `offset`.
    public static func visibleRect(frame: CGRect, zoom: CGFloat, offset: CGPoint, media: CGRect) -> CGRect {
        CGRect(x: media.midX + (frame.minX - media.midX - offset.x) / zoom,
               y: media.midY + (frame.minY - media.midY - offset.y) / zoom,
               width: frame.width / zoom, height: frame.height / zoom)
    }

    /// New offset after zooming from `oldZoom` to `newZoom` with the media point under `anchor` held still.
    public static func offset(afterZoomFrom oldZoom: CGFloat, to newZoom: CGFloat, offset: CGPoint,
                              anchor: CGPoint, media: CGRect) -> CGPoint {
        let ratio = newZoom / oldZoom
        return CGPoint(x: (anchor.x - media.midX) - ratio * (anchor.x - media.midX - offset.x),
                       y: (anchor.y - media.midY) - ratio * (anchor.y - media.midY - offset.y))
    }

    /// Corner order: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right.
    public static func corners(of rect: CGRect) -> [CGPoint] {
        [rect.origin,
         CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY),
         CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    /// Result of dragging `corner` of `start` by `translation`; the opposite corner stays put.
    public static func resized(_ start: CGRect, corner: Int, translation: CGPoint,
                               aspectRatio: CGFloat?, in media: CGRect) -> CGRect {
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
        var width = max(minimumViewSide, abs(cornerPoint.x - anchor.x))
        var height = max(minimumViewSide, abs(cornerPoint.y - anchor.y))
        if let ratio = aspectRatio, ratio > 0 {
            if width / ratio > height {
                height = width / ratio
            } else {
                width = height * ratio
            }
            let scale = min(1, media.width / width, media.height / height)
            width *= scale
            height *= scale
        } else {
            width = min(width, media.width)
            height = min(height, media.height)
        }
        let originX = cornerPoint.x < anchor.x ? anchor.x - width : anchor.x
        let originY = cornerPoint.y < anchor.y ? anchor.y - height : anchor.y
        return clamped(CGRect(x: originX, y: originY, width: width, height: height), to: media)
    }
}
