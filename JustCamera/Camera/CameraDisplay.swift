import AVFoundation
import UIKit

final class CameraDisplayDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene,
              let display = (UIApplication.shared.delegate as? AppDelegate)?.environment.display else { return }

        let controller = UIViewController()
        let surface = CameraDisplayView()
        controller.view = surface
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        self.window = window
        display.connect(surface)
        window.isHidden = false
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.environment.display.disconnect()
        window = nil
    }
}

final class CameraDisplayView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let photoView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        imageView.isHidden = true
        imageView.clipsToBounds = true
        return imageView
    }()
    /// Clips the library photo to the 16:9 stage, like `mediaContainer` does for video.
    private let photoContainer = UIView()
    private let mediaPlayerLayer = AVPlayerLayer()
    /// Window in the corner that holds library video over the live camera.
    private let mediaContainer = CALayer()
    private var photoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var videoQuarterTurns = 0
    private var itemObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    /// Aspect of the phone's preview; the recording is the 16:9 frame inside it, and the TV shows just that.
    var recordingViewAspect: CGFloat = 16.0 / 9.0 {
        didSet { if oldValue != recordingViewAspect { setNeedsLayout() } }
    }
    var rotationDegrees: CGFloat = 0 {
        didSet {
            if oldValue != rotationDegrees { setNeedsLayout() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = false
        displayLayer.masksToBounds = false
        displayLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(displayLayer)
        mediaPlayerLayer.videoGravity = .resize
        mediaPlayerLayer.backgroundColor = UIColor.black.cgColor
        mediaPlayerLayer.isHidden = true
        mediaContainer.masksToBounds = true
        mediaContainer.isHidden = true
        mediaContainer.cornerRadius = 12
        mediaContainer.cornerCurve = .continuous
        mediaContainer.borderWidth = 3
        mediaContainer.borderColor = UIColor.white.cgColor
        mediaContainer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(mediaContainer)
        mediaContainer.addSublayer(mediaPlayerLayer)
        photoContainer.clipsToBounds = true
        photoContainer.isHidden = true
        addSubview(photoContainer)
        photoContainer.addSubview(photoView)
    }

    required init?(coder: NSCoder) { fatalError("CameraDisplayView is created programmatically") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radians = rotationDegrees * .pi / 180
        let size = bounds.applying(CGAffineTransform(rotationAngle: -radians)).standardized.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPhoto()
        layoutVideo()
        let swapsAxes = abs(Int((rotationDegrees / 90).rounded())) % 2 == 1
        // Landscape: the TV shows the recorded 16:9 area. Phone upright: the level picture fills the TV, cropped.
        let fraction = swapsAxes ? 1 : RecordingFrameSize.visibleFraction(pictureAspect: 16.0 / 9.0,
                                                                          viewAspect: recordingViewAspect)
        let zoom = 1.02 / fraction
        displayLayer.bounds = CGRect(x: 0, y: 0, width: size.width * zoom, height: size.height * zoom)
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: radians))
        CATransaction.commit()
    }

    func showPhoto(_ image: UIImage) {
        photoView.image = image
        photoView.contentMode = .scaleToFill
        photoView.isHidden = false
        photoContainer.isHidden = false
        mediaPlayerLayer.player = nil
        itemObservation = nil
        sizeObservation = nil
        mediaPlayerLayer.isHidden = true
        mediaContainer.isHidden = true
        displayLayer.isHidden = true
        clipsToBounds = true
        setNeedsLayout()
    }

    func setPhotoViewport(_ normalized: CGRect) {
        photoViewport = Self.sanitizedViewport(normalized)
        setNeedsLayout()
    }

    func showVideo(_ player: AVPlayer) {
        photoView.image = nil
        photoView.isHidden = true
        photoContainer.isHidden = true
        mediaPlayerLayer.player = player
        observeVideoSize(of: player)
        mediaPlayerLayer.isHidden = false
        mediaContainer.isHidden = false
        // The camera stays full screen; the video is a window over it.
        displayLayer.isHidden = false
        clipsToBounds = false
        setNeedsLayout()
    }

    /// The video size is unknown until the item loads; lay out again once it is known.
    private func observeVideoSize(of player: AVPlayer) {
        sizeObservation = nil
        itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async { self?.observeSize(of: player.currentItem) }
        }
    }

    private func observeSize(of item: AVPlayerItem?) {
        setNeedsLayout()
        sizeObservation = item?.observe(\.presentationSize, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.setNeedsLayout() }
        }
    }

    func setVideoRotation(_ quarterTurns: Int) {
        videoQuarterTurns = ((quarterTurns % 4) + 4) % 4
        setNeedsLayout()
    }

    /// Largest 16:9 rect centered on the TV surface. Library media is staged
    /// here so its size is always 16:9 regardless of the mirrored canvas.
    private var stageRect: CGRect { Self.stageRect(in: bounds) }

    nonisolated static func stageRect(in bounds: CGRect) -> CGRect {
        let aspect: CGFloat = 16.0 / 9.0
        var width = bounds.width
        var height = width / aspect
        if height > bounds.height {
            height = bounds.height
            width = height * aspect
        }
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                      width: width, height: height)
    }

    private func layoutPhoto() {
        let stage = stageRect
        photoContainer.frame = stage
        let local = CGRect(origin: .zero, size: stage.size)
        guard let image = photoView.image, image.size.width > 0, image.size.height > 0,
              photoViewport.width > 0, photoViewport.height > 0 else {
            photoView.frame = local
            return
        }
        // Same rule as video: wider than the stage is cropped at the sides to
        // fill it; narrower (portrait) stays fitted by height.
        let fill = Self.fillViewport(photoViewport, mediaSize: image.size, stageAspect: stage.width / max(stage.height, 1))
        let visible = CGSize(width: image.size.width * fill.width, height: image.size.height * fill.height)
        photoView.frame = Self.frame(for: visible, viewport: fill, in: local)
    }

    /// Narrows `viewport` horizontally when its visible aspect is wider than the stage.
    nonisolated static func fillViewport(_ viewport: CGRect, mediaSize: CGSize, stageAspect: CGFloat) -> CGRect {
        let visibleAspect = (mediaSize.width * viewport.width) / max(mediaSize.height * viewport.height, 1)
        guard visibleAspect > stageAspect else { return viewport }
        let fraction = stageAspect / visibleAspect
        return CGRect(x: viewport.minX + viewport.width * (1 - fraction) / 2,
                      y: viewport.minY,
                      width: viewport.width * fraction,
                      height: viewport.height)
    }

    /// The whole video, turned as on the phone, in a window over the camera. The phone's zoom is not repeated
    /// there: the window is too small for it to help.
    private func layoutVideo() {
        let native = mediaPlayerLayer.player?.currentItem?.presentationSize ?? .zero
        let turns = videoQuarterTurns
        let oriented = turns % 2 == 1 ? CGSize(width: native.height, height: native.width) : native
        let window = TVPictureInPicture.frame(videoSize: oriented, in: bounds)
        // Size not known yet: keep the window hidden instead of showing an empty frame.
        mediaContainer.opacity = window.isEmpty ? 0 : 1
        guard !window.isEmpty else { return }
        mediaContainer.frame = window
        mediaPlayerLayer.videoGravity = .resize
        let local = CGRect(origin: .zero, size: window.size)
        let nativeSize = turns % 2 == 1 ? CGSize(width: local.height, height: local.width) : local.size
        mediaPlayerLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        mediaPlayerLayer.setAffineTransform(.identity)
        mediaPlayerLayer.bounds = CGRect(origin: .zero, size: nativeSize)
        mediaPlayerLayer.position = CGPoint(x: local.midX, y: local.midY)
        mediaPlayerLayer.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2))
    }

    nonisolated static func sanitizedViewport(_ rect: CGRect) -> CGRect {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let clamped = rect.standardized.intersection(unit)
        if clamped.isNull || clamped.width < 0.001 || clamped.height < 0.001 { return unit }
        return clamped
    }

    /// Places the full media so `viewport` (normalized) aspect-fits inside `bounds`.
    nonisolated static func frame(for visibleSize: CGSize, viewport: CGRect, in bounds: CGRect) -> CGRect {
        guard visibleSize.width > 0, visibleSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let fittedScale = min(bounds.width / visibleSize.width, bounds.height / visibleSize.height)
        let fitted = CGSize(width: visibleSize.width * fittedScale, height: visibleSize.height * fittedScale)
        let fittedOrigin = CGPoint(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2)
        let full = CGSize(width: fitted.width / viewport.width, height: fitted.height / viewport.height)
        return CGRect(x: fittedOrigin.x - viewport.minX * full.width,
                      y: fittedOrigin.y - viewport.minY * full.height,
                      width: full.width,
                      height: full.height)
    }

    func showCamera() {
        photoView.image = nil
        photoView.isHidden = true
        mediaPlayerLayer.player = nil
        itemObservation = nil
        sizeObservation = nil
        mediaPlayerLayer.isHidden = true
        mediaContainer.isHidden = true
        displayLayer.isHidden = false
        clipsToBounds = false
        setNeedsLayout()
    }
}
