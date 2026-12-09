import AVFoundation
import AVKit
import UIKit

private final class FittedVideoView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

final class LibraryPlayerViewController: AVPlayerViewController, UIGestureRecognizerDelegate {
    /// Set by the library before the player is shown.
    var media: MediaStore!
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onClose: (() -> Void)?
    var isReadyToPage: Bool { zoom <= 1.01 }
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero
    private var pinchStartZoom: CGFloat = 1
    private var panStart = CGPoint.zero
    private var quarterTurns = 0
    private var sizeObservation: NSKeyValueObservation?
    private var chromeTimer: Timer?
    private weak var videoLayer: AVPlayerLayer?
    private var layerTakenOver = false
    private var systemVideoHidden = false
    private let fittedVideo = FittedVideoView()
    private let closeButton = UIButton()
    private let rotateButton = UIButton()
    private let editButton = UIButton()

    override var player: AVPlayer? {
        get { super.player }
        set {
            newValue?.isMuted = true
            super.player = newValue
            observePresentationSize()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        videoGravity = .resizeAspect
        fittedVideo.isHidden = true
        fittedVideo.isUserInteractionEnabled = false
        fittedVideo.playerLayer.videoGravity = .resizeAspect
        configureChrome()
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pinch.delegate = self
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        panGesture.delegate = self
        panGesture.maximumNumberOfTouches = 2
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(panGesture)
        view.addGestureRecognizer(doubleTap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        chromeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.syncChrome() }
        RunLoop.main.add(timer, forMode: .common)
        chromeTimer = timer
        syncChrome()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        chromeTimer?.invalidate()
        chromeTimer = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(closeButton)
        view.bringSubviewToFront(rotateButton)
        view.bringSubviewToFront(editButton)
        syncChrome()
        guard quarterTurns != 0 || zoom > 1.01 || pan != .zero else {
            videoGravity = .resizeAspect
            return
        }
        applyViewport()
    }

    private func configureChrome() {
        var closeConfiguration = UIButton.Configuration.glass()
        closeConfiguration.image = UIImage(systemName: "xmark")
        closeConfiguration.cornerStyle = .capsule
        closeButton.configuration = closeConfiguration
        closeButton.accessibilityLabel = "Закрыть видео"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.onClose?()
        }, for: .touchUpInside)

        var rotateConfiguration = UIButton.Configuration.glass()
        rotateConfiguration.image = UIImage(systemName: "rotate.right")
        rotateConfiguration.cornerStyle = .capsule
        rotateButton.configuration = rotateConfiguration
        rotateButton.accessibilityLabel = "Повернуть"
        rotateButton.translatesAutoresizingMaskIntoConstraints = false
        rotateButton.addAction(UIAction { [weak self] _ in self?.rotateContent() }, for: .touchUpInside)

        var editConfiguration = UIButton.Configuration.glass()
        editConfiguration.image = UIImage(systemName: "scissors")
        editConfiguration.cornerStyle = .capsule
        editButton.configuration = editConfiguration
        editButton.accessibilityLabel = "Редактировать видео"
        editButton.translatesAutoresizingMaskIntoConstraints = false
        editButton.addAction(UIAction { [weak self] _ in self?.editContent() }, for: .touchUpInside)

        view.addSubview(closeButton)
        view.addSubview(rotateButton)
        view.addSubview(editButton)
        NSLayoutConstraint.activate([
            closeButton.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            rotateButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            rotateButton.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 12),
            rotateButton.widthAnchor.constraint(equalToConstant: 44),
            rotateButton.heightAnchor.constraint(equalToConstant: 44),
            editButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            editButton.leadingAnchor.constraint(equalTo: rotateButton.trailingAnchor, constant: 12),
            editButton.widthAnchor.constraint(equalToConstant: 44),
            editButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func editContent() {
        ButtonHaptics.shared.play()
        guard let url = (player?.currentItem?.asset as? AVURLAsset)?.url else { return }
        player?.pause()
        showAppOverlay(VideoEditorViewController(url: url, media: media))
    }

    private func syncChrome() {
        let visible = systemControlsVisible()
        guard closeButton.alpha != (visible ? 1 : 0) else { return }
        UIView.animate(withDuration: 0.2) {
            self.closeButton.alpha = visible ? 1 : 0
            self.rotateButton.alpha = visible ? 1 : 0
            self.editButton.alpha = visible ? 1 : 0
        }
        closeButton.isUserInteractionEnabled = visible
        rotateButton.isUserInteractionEnabled = visible
        editButton.isUserInteractionEnabled = visible
    }

    func showPagedVideo() {
        quarterTurns = 0
        zoom = 1
        pan = .zero
        videoGravity = .resizeAspect
        let layer = videoLayer ?? playerLayer(in: view.layer)
        videoLayer = layer
        if layerTakenOver {
            layer?.setAffineTransform(.identity)
            layer?.frame = view.bounds
        }
        layerTakenOver = false
        layer?.setAffineTransform(.identity)
        observePresentationSize()
        applyViewport()
        player?.play()
    }

    /// The player does not publish whether its transport is on screen. Walk the real buttons: their containers often stay opaque while the buttons fade.
    private func systemControlsVisible() -> Bool {
        var smallFound = 0
        var smallVisible = 0
        var barFound = false
        var barVisible = false
        func walk(_ candidate: UIView, ancestorsShown: Bool) {
            if candidate === closeButton || candidate === rotateButton || candidate === editButton || candidate === contentOverlayView { return }
            if isVideoSurface(candidate) { return }
            let shown = ancestorsShown && !candidate.isHidden && candidate.alpha > 0.2
            if isSystemChrome(candidate) {
                let small = candidate.bounds.height > 8 && candidate.bounds.height < 96 && candidate.bounds.width < 180
                if small {
                    smallFound += 1
                    if shown { smallVisible += 1 }
                } else if candidate.bounds.height > 8 {
                    barFound = true
                    if shown { barVisible = true }
                }
            }
            let childrenShown = ancestorsShown && !candidate.isHidden && candidate.alpha > 0.05
            for child in candidate.subviews {
                walk(child, ancestorsShown: childrenShown)
            }
        }
        walk(view, ancestorsShown: true)
        if smallFound > 0 { return smallVisible > 0 }
        if barFound { return barVisible }
        return true
    }

    private func isSystemChrome(_ candidate: UIView) -> Bool {
        if candidate is UIControl { return true }
        if candidate.accessibilityTraits.contains(.button), candidate.bounds.height > 8, candidate.bounds.height < 96 {
            return true
        }
        let name = String(describing: type(of: candidate))
        return name.contains("Button") || name.contains("Transport") || name.contains("Playback")
            || name.contains("Scrubber") || name.contains("Volume") || name.contains("ControlBar")
    }

    private func isVideoSurface(_ candidate: UIView) -> Bool {
        if candidate.layer is AVPlayerLayer { return true }
        if candidate.layer.sublayers?.contains(where: { $0 is AVPlayerLayer }) == true { return true }
        let name = String(describing: type(of: candidate))
        return name.contains("PlayerLayer") || name.contains("VideoLayer")
    }

    private func rotateContent() {
        ButtonHaptics.shared.play()
        quarterTurns = (quarterTurns + 1) % 4
        zoom = 1
        pan = .zero
        applyViewport()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UIPanGestureRecognizer else { return true }
        guard zoom > 1.01 else { return false }
        let transportTop = view.bounds.height - view.safeAreaInsets.bottom - 72
        return gestureRecognizer.location(in: view).y < transportTop
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let isZoom = gestureRecognizer is UIPinchGestureRecognizer || gestureRecognizer is UIPanGestureRecognizer
        let otherIsZoom = other is UIPinchGestureRecognizer || other is UIPanGestureRecognizer
        return isZoom && otherIsZoom
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began { pinchStartZoom = zoom }
        guard gesture.state == .began || gesture.state == .changed else { return }
        zoom = min(6, max(1, pinchStartZoom * gesture.scale))
        if zoom <= 1 { pan = .zero }
        pan = clampedPan(pan)
        applyViewport()
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { panStart = pan }
        guard gesture.state == .began || gesture.state == .changed else { return }
        let translation = gesture.translation(in: view)
        pan = clampedPan(CGPoint(x: panStart.x + translation.x, y: panStart.y + translation.y))
        applyViewport()
    }

    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        if zoom > 1 {
            zoom = 1
            pan = .zero
        } else {
            zoom = 3
            let point = gesture.location(in: view)
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            pan = clampedPan(CGPoint(x: (center.x - point.x) * zoom, y: (center.y - point.y) * zoom))
        }
        applyViewport()
    }

    private func observePresentationSize() {
        sizeObservation = player?.currentItem?.observe(\.presentationSize, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyViewport() }
        }
    }

    private func applyViewport() {
        let layer = videoLayer ?? playerLayer(in: view.layer)
        videoLayer = layer
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let resting = quarterTurns == 0 && zoom <= 1.01 && pan == .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if quarterTurns == 0 {
            hideFittedVideo()
            if layerTakenOver {
                videoGravity = .resizeAspect
                layer?.setAffineTransform(.identity)
                layer?.frame = view.bounds
                layerTakenOver = false
            }
            if resting {
                layer?.setAffineTransform(.identity)
            } else {
                layer?.setAffineTransform(CGAffineTransform(scaleX: zoom, y: zoom)
                    .translatedBy(x: pan.x / zoom, y: pan.y / zoom))
            }
        } else {
            showFittedVideo()
        }
        CATransaction.commit()
        let viewport = (zoom <= 1.01 && pan == .zero) ? full : visibleNormalizedRect()
        let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController
        camera?.updateLibraryVideoRotation(quarterTurns)
        camera?.updateLibraryVideoViewport(viewport)
    }

    /// The player controller resets its own layer to the full view on every layout. A rotation
    /// applied there gets stretched. This view sits in the content overlay, which the controller does not resize.
    private func showFittedVideo() {
        let nativeSize = player?.currentItem?.presentationSize ?? .zero
        guard nativeSize.width > 1, nativeSize.height > 1, let overlay = contentOverlayView else { return }
        if fittedVideo.superview !== overlay {
            overlay.addSubview(fittedVideo)
        }
        overlay.backgroundColor = .black
        overlay.clipsToBounds = true
        fittedVideo.isHidden = false
        fittedVideo.playerLayer.player = player
        fittedVideo.playerLayer.videoGravity = .resizeAspect
        let oriented = baseFitRect()
        let scaled = CGSize(width: oriented.width * zoom, height: oriented.height * zoom)
        let preRotation = quarterTurns % 2 == 1
            ? CGSize(width: scaled.height, height: scaled.width)
            : scaled
        let center = CGPoint(x: view.bounds.midX + pan.x, y: view.bounds.midY + pan.y)
        UIView.performWithoutAnimation {
            fittedVideo.transform = .identity
            fittedVideo.bounds = CGRect(origin: .zero, size: preRotation)
            fittedVideo.center = overlay.convert(center, from: view)
            fittedVideo.transform = CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2)
        }
        setSystemVideoHidden(true)
        view.bringSubviewToFront(closeButton)
        view.bringSubviewToFront(rotateButton)
        view.bringSubviewToFront(editButton)
    }

    private func hideFittedVideo() {
        fittedVideo.isHidden = true
        fittedVideo.playerLayer.player = nil
        fittedVideo.transform = .identity
        contentOverlayView?.backgroundColor = .clear
        setSystemVideoHidden(false)
    }

    private func setSystemVideoHidden(_ hidden: Bool) {
        guard let system = videoLayer, system !== view.layer else { return }
        if hidden {
            system.opacity = 0
            systemVideoHidden = true
        } else if systemVideoHidden {
            system.opacity = 1
            systemVideoHidden = false
        }
    }

    private func playerLayer(in layer: CALayer) -> AVPlayerLayer? {
        if let playerLayer = layer as? AVPlayerLayer { return playerLayer }
        for child in layer.sublayers ?? [] {
            if let found = playerLayer(in: child) { return found }
        }
        return nil
    }

    private func baseFitRect() -> CGRect {
        let viewSize = view.bounds.size
        let native = player?.currentItem?.presentationSize ?? .zero
        let video = quarterTurns % 2 == 1 ? CGSize(width: native.height, height: native.width) : native
        guard video.width > 0, video.height > 0, viewSize.width > 0, viewSize.height > 0 else { return view.bounds }
        let scale = min(viewSize.width / video.width, viewSize.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    private func clampedPan(_ proposed: CGPoint) -> CGPoint {
        let viewSize = view.bounds.size
        let base = baseFitRect()
        let z = max(zoom, 1)
        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        var result = proposed
        let width = base.width * z
        if width <= viewSize.width + 0.5 {
            result.x = 0
        } else {
            let origin = center.x - (center.x - base.minX) * z
            result.x = min(max(proposed.x, viewSize.width - width - origin), -origin)
        }
        let height = base.height * z
        if height <= viewSize.height + 0.5 {
            result.y = 0
        } else {
            let origin = center.y - (center.y - base.minY) * z
            result.y = min(max(proposed.y, viewSize.height - height - origin), -origin)
        }
        return result
    }

    private func visibleNormalizedRect() -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let viewSize = view.bounds.size
        let video = player?.currentItem?.presentationSize ?? .zero
        guard video.width > 0, video.height > 0, viewSize.width > 0, viewSize.height > 0 else { return full }
        let base = baseFitRect()
        let z = max(zoom, 1)
        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let zoomed = CGRect(
            x: center.x - (center.x - base.minX) * z + pan.x,
            y: center.y - (center.y - base.minY) * z + pan.y,
            width: base.width * z,
            height: base.height * z
        )
        let visible = CGRect(origin: .zero, size: viewSize).intersection(zoomed)
        guard !visible.isNull, zoomed.width > 0, zoomed.height > 0 else { return full }
        return CGRect(
            x: (visible.minX - zoomed.minX) / zoomed.width,
            y: (visible.minY - zoomed.minY) / zoomed.height,
            width: visible.width / zoomed.width,
            height: visible.height / zoomed.height
        )
    }
}
