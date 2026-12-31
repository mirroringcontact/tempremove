import ImageIO
import UIKit

public enum MediaImage {
    public static func load(_ url: URL, maximumDimension: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// `image` turned clockwise. Only the orientation tag changes, nothing is redrawn.
    public static func rotated(_ image: UIImage, quarterTurns: Int) -> UIImage {
        guard let pixels = image.cgImage else { return image }
        let orientations: [UIImage.Orientation] = [.up, .right, .down, .left]
        return UIImage(cgImage: pixels, scale: image.scale, orientation: orientations[quarterTurns & 3])
    }
}
