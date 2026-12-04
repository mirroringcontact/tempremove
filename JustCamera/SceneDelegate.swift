//
//  SceneDelegate.swift
//  JustCamera
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import UIKit
import AVFoundation

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?


    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        VideoLibrary.prepareStorage()
        guard let windowScene = scene as? UIWindowScene, let window else { return }
        let screen = windowScene.screen
        window.frame = windowScene.coordinateSpace.convert(screen.bounds, from: screen.coordinateSpace)
        if let rootView = window.rootViewController?.view {
            rootView.frame = window.convert(screen.bounds, from: screen.coordinateSpace)
            rootView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // Called as the scene is being released by the system.
        // This occurs shortly after the scene enters the background, or when its session is discarded.
        // Release any resources associated with this scene that can be re-created the next time the scene connects.
        // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // Called when the scene has moved from an inactive state to an active state.
        // Use this method to restart any tasks that were paused (or not yet started) when the scene was inactive.
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // Called as the scene transitions from the background to the foreground.
        // Use this method to undo the changes made on entering the background.
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to save data, release shared resources, and store enough scene-specific state information
        // to restore the scene back to its current state.
    }


}

final class CameraDisplayDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene,
              let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController else { return }

        let controller = UIViewController()
        let surface = CameraDisplayView()
        controller.view = surface
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        self.window = window
        camera.connectTVPreview(surface)
        window.isHidden = false
        LayoutDiagnostics.view(window, label: "TV.window.connected")
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.disconnectTVPreview()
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
    private let mediaPlayerLayer = AVPlayerLayer()
    /// Clips library video to the 16:9 stage so cropped fill never spills outside it.
    private let mediaContainer = CALayer()
    private var photoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var videoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var videoQuarterTurns = 0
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
        layer.addSublayer(mediaContainer)
        mediaContainer.addSublayer(mediaPlayerLayer)
        addSubview(photoView)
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
        displayLayer.bounds = CGRect(x: 0, y: 0, width: size.width * 1.02, height: size.height * 1.02)
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: radians))
        CATransaction.commit()
        LayoutDiagnostics.view(self, label: "TV.cameraView")
        LayoutDiagnostics.layer(displayLayer, label: "TV.cameraLayer")
    }

    func showPhoto(_ image: UIImage) {
        photoView.image = image
        photoView.contentMode = .scaleToFill
        photoView.isHidden = false
        mediaPlayerLayer.player = nil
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
        mediaPlayerLayer.player = player
        mediaPlayerLayer.isHidden = false
        mediaContainer.isHidden = false
        displayLayer.isHidden = true
        clipsToBounds = true
        setNeedsLayout()
    }

    func setVideoViewport(_ normalized: CGRect) {
        videoViewport = Self.sanitizedViewport(normalized)
        setNeedsLayout()
    }

    func setVideoRotation(_ quarterTurns: Int) {
        videoQuarterTurns = ((quarterTurns % 4) + 4) % 4
        setNeedsLayout()
    }

    /// Largest 16:9 rect centered on the TV surface. Library media is staged
    /// here so its size is always 16:9 regardless of the mirrored canvas.
    private var stageRect: CGRect {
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
        guard let image = photoView.image, photoViewport.width > 0, photoViewport.height > 0 else {
            photoView.frame = stageRect
            return
        }
        let visible = CGSize(width: image.size.width * photoViewport.width,
                             height: image.size.height * photoViewport.height)
        photoView.frame = Self.frame(for: visible, viewport: photoViewport, in: stageRect)
    }

    private func layoutVideo() {
        let stage = stageRect
        mediaContainer.frame = stage
        let local = CGRect(origin: .zero, size: stage.size)
        let native = mediaPlayerLayer.player?.currentItem?.presentationSize ?? .zero
        guard native.width > 0, native.height > 0, videoViewport.width > 0, videoViewport.height > 0 else {
            mediaPlayerLayer.videoGravity = .resizeAspectFill
            mediaPlayerLayer.setAffineTransform(.identity)
            mediaPlayerLayer.frame = local
            return
        }
        let turns = videoQuarterTurns
        let oriented = turns % 2 == 1 ? CGSize(width: native.height, height: native.width) : native
        mediaPlayerLayer.videoGravity = .resize
        // Wider than 16:9: crop the sides symmetrically so the stage is fully
        // covered with no black bars. Narrower (portrait): keep the whole frame
        // fitted by height instead of blowing it up to 16:9.
        let visibleAspect = (oriented.width * videoViewport.width) / max(oriented.height * videoViewport.height, 1)
        let stageAspect = stage.width / max(stage.height, 1)
        var fill = videoViewport
        if visibleAspect > stageAspect {
            let fraction = stageAspect / visibleAspect
            fill = CGRect(x: videoViewport.minX + videoViewport.width * (1 - fraction) / 2,
                          y: videoViewport.minY,
                          width: videoViewport.width * fraction,
                          height: videoViewport.height)
        }
        let visible = CGSize(width: oriented.width * fill.width,
                             height: oriented.height * fill.height)
        let full = Self.frame(for: visible, viewport: fill, in: local)
        let nativeSize = turns % 2 == 1 ? CGSize(width: full.height, height: full.width) : full.size
        mediaPlayerLayer.bounds = CGRect(origin: .zero, size: nativeSize)
        mediaPlayerLayer.position = CGPoint(x: full.midX, y: full.midY)
        mediaPlayerLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        mediaPlayerLayer.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2))
    }

    private static func sanitizedViewport(_ rect: CGRect) -> CGRect {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let clamped = rect.standardized.intersection(unit)
        if clamped.isNull || clamped.width < 0.001 || clamped.height < 0.001 { return unit }
        return clamped
    }

    /// Places the full media so `viewport` (normalized) aspect-fits inside `bounds`.
    static func frame(for visibleSize: CGSize, viewport: CGRect, in bounds: CGRect) -> CGRect {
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
        mediaPlayerLayer.isHidden = true
        mediaContainer.isHidden = true
        displayLayer.isHidden = false
        clipsToBounds = false
        setNeedsLayout()
    }
}
