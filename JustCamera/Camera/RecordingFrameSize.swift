import CoreGraphics

/// Output size of a recording: the camera frame rotated by `rotationRadians`, then cropped
/// to the preview aspect. Both sides are even (H.264 requirement) and at least 2.
struct RecordingFrameSize: Equatable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// The whole camera frame after rotation, no crop: the camera preset is 16:9, so the file is 16:9.
    init(sourceWidth: Int32, sourceHeight: Int32, rotationRadians: CGFloat) {
        let swapsAxes = abs(Int((rotationRadians / (.pi / 2)).rounded())) % 2 == 1
        let width = Int(swapsAxes ? sourceHeight : sourceWidth)
        let height = Int(swapsAxes ? sourceWidth : sourceHeight)
        self.init(width: max(2, width & ~1), height: max(2, height & ~1))
    }

    init(sourceWidth: Int32, sourceHeight: Int32, rotationRadians: CGFloat, previewAspect: CGFloat) {
        let swapsAxes = abs(Int((rotationRadians / (.pi / 2)).rounded())) % 2 == 1
        let orientedWidth = CGFloat(swapsAxes ? sourceHeight : sourceWidth)
        let orientedHeight = CGFloat(swapsAxes ? sourceWidth : sourceHeight)
        let aspect = max(previewAspect, 0.01)
        var width = Int(orientedWidth.rounded())
        var height = Int((CGFloat(width) / aspect).rounded())
        if CGFloat(height) > orientedHeight {
            height = Int(orientedHeight.rounded())
            width = Int((CGFloat(height) * aspect).rounded())
        }
        self.width = max(2, width & ~1)
        self.height = max(2, height & ~1)
    }
}
