import CoreGraphics

/// Output size of a recording: the camera frame rotated by `rotationRadians`, then the centre
/// part of it that lies inside the 16:9 frame drawn over the preview (aspect fill of the preview).
/// Both sides are even (H.264 requirement) and at least 2.
public struct RecordingFrameSize: Equatable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// `levelBand`: the phone is upright and the frame is turned level, so the file is the widest 16:9
    /// band across the turned picture, the same one the TV shows.
    init(sourceWidth: Int32, sourceHeight: Int32, rotationRadians: CGFloat, viewAspect: CGFloat,
         levelBand: Bool = false) {
        let swapsAxes = abs(Int((rotationRadians / (.pi / 2)).rounded())) % 2 == 1
        let orientedWidth = CGFloat(swapsAxes ? sourceHeight : sourceWidth)
        let orientedHeight = CGFloat(swapsAxes ? sourceWidth : sourceHeight)
        if levelBand {
            let width = min(orientedWidth, orientedHeight * 16 / 9)
            self.width = max(2, Int(width.rounded(.down)) & ~1)
            self.height = max(2, Int((width * 9 / 16).rounded(.down)) & ~1)
            return
        }
        let fraction = Self.visibleFraction(pictureAspect: orientedWidth / max(orientedHeight, 1), viewAspect: viewAspect)
        self.width = max(2, Int((orientedWidth * fraction).rounded(.down)) & ~1)
        self.height = max(2, Int((orientedHeight * fraction).rounded(.down)) & ~1)
    }

    /// Share of the picture's width (and height) that the 16:9 frame covers when the picture
    /// fills a view of `viewAspect` (aspect fill) and the frame is the biggest one that fits the view.
    public static func visibleFraction(pictureAspect: CGFloat, viewAspect: CGFloat) -> CGFloat {
        let picture = max(pictureAspect, 0.01)
        let view = max(viewAspect, 0.01)
        return min(1, min(picture / view, view / picture))
    }

    /// Phone held upright: the level band the TV shows, in view coordinates. The landscape picture
    /// fills the view (aspect fill); the band runs along its whole short side and is `pictureAspect`
    /// times shorter across, so it is a narrow strip along the view's height.
    public static func uprightFrame(in bounds: CGRect, pictureAspect: CGFloat = 16.0 / 9.0) -> CGRect {
        let aspect = max(pictureAspect, 0.01)
        let pictureHeight = max(bounds.height, bounds.width / aspect)
        let width = min(bounds.width, pictureHeight / aspect)
        return CGRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: bounds.height)
    }

    /// The frame, in view coordinates: the biggest rect of `aspect` centred in `bounds`.
    public static func frame(in bounds: CGRect, aspect: CGFloat) -> CGRect {
        let aspect = max(aspect, 0.01)
        var size = CGSize(width: bounds.width, height: bounds.width / aspect)
        if size.height > bounds.height { size = CGSize(width: bounds.height * aspect, height: bounds.height) }
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}
