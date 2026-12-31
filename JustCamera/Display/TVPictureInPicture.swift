import CoreGraphics

/// Where library video sits on the TV while the camera fills the screen behind it.
/// How the TV shows library video: small window, whole screen, or a half-screen window.
enum TVVideoLayout {
    case mini, full, half

    var next: TVVideoLayout {
        switch self {
        case .mini: return .half
        case .half: return .full
        case .full: return .mini
        }
    }

    /// Window size relative to the mini window.
    var windowScale: CGFloat { self == .half ? 2 : 1 }
}

enum TVPictureInPicture {
    /// Share of the TV width the window may take at most.
    static let maxWidthFraction: CGFloat = 0.3
    /// Share of the TV height the window may take at most (portrait video).
    static let maxHeightFraction: CGFloat = 0.45
    /// Gap to the TV edges, large enough to stay clear of overscan.
    static let marginFraction: CGFloat = 0.04

    /// Bottom-right window that fits the whole video (already turned) at its own aspect.
    static func frame(videoSize: CGSize, in bounds: CGRect, scale windowScale: CGFloat = 1) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let maxWidth = bounds.width * maxWidthFraction * windowScale
        let maxHeight = bounds.height * maxHeightFraction * windowScale
        let scale = min(maxWidth / videoSize.width, maxHeight / videoSize.height)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        let margin = min(bounds.width, bounds.height) * marginFraction
        return CGRect(x: bounds.maxX - margin - size.width,
                      y: bounds.maxY - margin - size.height,
                      width: size.width,
                      height: size.height)
    }
}
