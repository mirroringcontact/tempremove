import AVFoundation
import AVKit
import CoreImage
import Darwin
import UIKit

final class ViewController: UIViewController, UIGestureRecognizerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        cameraInterfaceOrientations(libraryOrLockVisible: allowsLandscapeLeft)
    }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    private var allowsLandscapeLeft: Bool {
        appLockController != nil || libraryController != nil
    }

    @IBOutlet weak var darkView: UIView!
    @IBOutlet weak var videoView: UIView!
    @IBOutlet weak var leftBottomView: UIView!
    @IBOutlet weak var rightTopView: UIView!
    @IBOutlet weak var flipButton: UIButton!
    @IBOutlet weak var libraryButton: UIButton!
    @IBOutlet weak var recordButton: UIButton!
    @IBOutlet weak var qualityButton: UIButton!
    
    let sessionQueue = DispatchQueue(label: "camera.session.queue")
    let videoOutputQueue = DispatchQueue(label: "camera.video.output.queue")
    let audioOutputQueue = DispatchQueue(label: "camera.audio.output.queue")
    let writerQueue = DispatchQueue(label: "camera.writer.queue")

    var captureSession: AVCaptureSession!
    // Accessed on sessionQueue.
    var isLibraryPlaybackActive = false
    var didSuspendCaptureForPlayback = false
    var previewLayer: AVCaptureVideoPreviewLayer!
    var previewRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    var previewRotationObservation: NSKeyValueObservation?
    var lastLandscapeOrientation: AVCaptureVideoOrientation = .landscapeRight
    var lastLandscapePreviewAngle: CGFloat = 0

    var tvRotationObservation: NSKeyValueObservation?
    var displayRegistration: UISceneAccessoryRegistration?
    var libraryController: VideoLibraryViewController?
    var isAppLocked = true
    var backgroundedAt: Date?
    weak var appLockController: LibraryPasswordController?
    let lockAfterBackground: TimeInterval = 5
    var overlays: [UIViewController] = []
    var closingOverlays: Set<ObjectIdentifier> = []
    var videoController: AVPlayerViewController?
    var onVideoClosed: (() -> Void)?
    var isLibraryTransitioning = false
    weak var tvSurface: CameraDisplayView?
    var tvPhotoImage: UIImage?
    var tvPhotoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    var tvVideoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    var tvVideoQuarterTurns = 0
    weak var tvPlayer: AVPlayer?
    var savedOverscan: UIScreen.OverscanCompensation?
    // Accessed only on videoOutputQueue.
    weak var tvRenderer: AVSampleBufferVideoRenderer?
    // Accessed only on videoOutputQueue.
    var tvShowsLibraryMedia = false

    var videoDataOutput: AVCaptureVideoDataOutput!
    var audioDataOutput: AVCaptureAudioDataOutput!

    var currentVideoInput: AVCaptureDeviceInput?
    var currentAudioInput: AVCaptureDeviceInput?

    var currentCameraPosition: AVCaptureDevice.Position = .back
    var isRecording = false
    var isWarmingUp = true

    var assetWriter: AVAssetWriter?
    var videoInput: AVAssetWriterInput?
    var audioInput: AVAssetWriterInput?
    var outputURL: URL?

    var sessionStarted = false
    var startTime: CMTime = .zero
    let recordingContext = CIContext(options: [.cacheIntermediates: false])
    var recordingAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    // Read and written on videoOutputQueue so each frame gets its own angle.
    var recordingRotation: CGFloat = 0
    // Width / height of the on-screen preview. The saved frame uses this aspect so it keeps the full screen width.
    var recordingPixelAspect: CGFloat = 16.0 / 9.0
    fileprivate var currentZoom: ZoomLevel = .defaultZoom
    var captureQuality: CaptureQuality = .uhd4K
    var qualityChangeID = 0
    private let qualityTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 22, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.alpha = 0
        label.isUserInteractionEnabled = false
        return label
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController = self
        let libraryHold = UILongPressGestureRecognizer(target: self, action: #selector(openLibraryClicked(_:)))
        libraryHold.minimumPressDuration = 1
        libraryHold.delegate = self
        libraryHold.delaysTouchesBegan = false
        libraryButton.addGestureRecognizer(libraryHold)
        let cameraHold = UILongPressGestureRecognizer(target: self, action: #selector(flipClicked(_:)))
        cameraHold.minimumPressDuration = 1
        cameraHold.delegate = self
        cameraHold.delaysTouchesBegan = false
        flipButton.addGestureRecognizer(cameraHold)
        setupRemoteControlEvents()
        observeAudioRouteChanges()
        installQualityTitle()
        setupCaptureSession()
        prepareWriterToSaveVideoToDiskWithoutDelay()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreviewOrientation()
        layoutCameraPreview()
    }

    func layoutCameraPreview() {
        videoView.clipsToBounds = false
        previewLayer?.masksToBounds = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer?.frame = videoView.bounds.insetBy(
            dx: -videoView.bounds.width * 0.01,
            dy: -videoView.bounds.height * 0.01
        )
        CATransaction.commit()
        let size = videoView.bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let aspect = size.width / size.height
        videoOutputQueue.async { self.recordingPixelAspect = aspect }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard let scene = view.window?.windowScene,
              !scene.effectiveGeometry.interfaceOrientation.isLandscape else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
        setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    func refreshInterfaceOrientation() {
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = view.window?.windowScene else { return }
        let current = scene.effectiveGeometry.interfaceOrientation
        if allowsLandscapeLeft {
            let mask = landscapeMaskAfterPortrait(device: UIDevice.current.orientation, interface: current)
            guard mask == .landscapeLeft, current != .landscapeLeft else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft)) { _ in }
            return
        }
        guard current != .landscapeRight else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        endLibraryPlayback()
        resumeCaptureSession()
        presentAppLockIfNeeded()
    }

    func noteEnteredBackground() {
        backgroundedAt = Date()
    }

    func noteReturnedToForeground() {
        guard let backgroundedAt else { return }
        let elapsed = Date().timeIntervalSince(backgroundedAt)
        self.backgroundedAt = nil
        guard elapsed > lockAfterBackground else { return }
        isAppLocked = true
        presentAppLockIfNeeded()
    }

    func noteBecameActive() {
        presentAppLockIfNeeded()
    }

    func presentAppLockIfNeeded() {
        guard isAppLocked, appLockController == nil, view.window != nil else { return }
        videoController?.player?.pause()
        let password = LibraryPasswordController()
        password.allowsCancel = false
        password.onSubmit = { [weak self] user in
            VideoLibrary.signIn(user)
            guard let self else { return }
            isAppLocked = false
            showCameraAfterUnlock()
            appLockController = nil
            refreshInterfaceOrientation()
        }
        appLockController = password
        showOverlay(password)
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func remoteControlReceived(with event: UIEvent?) {
        guard event?.type == .remoteControl else { return }

        switch event?.subtype {
        case .remoteControlPlay, .remoteControlPause, .remoteControlTogglePlayPause:
            toggleRecording(isNeedToSaveToFile: true)
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UILongPressGestureRecognizer,
              gestureRecognizer.view === libraryButton || gestureRecognizer.view === flipButton else { return true }
        ButtonHaptics.shared.play()
        return true
    }

    @objc func openLibraryClicked(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, libraryController == nil, !isAppLocked,
              !isLibraryTransitioning, overlays.isEmpty,
              view.window != nil else { return }
        presentLibrary()
    }

    func presentLibrary() {
        guard libraryController == nil, !isLibraryTransitioning, overlays.isEmpty,
              let window = view.window else { return }
        let library = VideoLibraryViewController()
        library.onClose = { [weak self] in self?.closeLibrary() }
        libraryController = library
        isLibraryTransitioning = true
        displayRegistration?.isEnabled = false
        addChild(library)
        library.beginAppearanceTransition(true, animated: true)
        let screen = window.screen
        library.view.frame = view.convert(screen.bounds, from: screen.coordinateSpace)
        library.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        library.view.accessibilityViewIsModal = true
        view.addSubview(library.view)
        refreshInterfaceOrientation()
        library.view.layoutIfNeeded()
        library.view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            library.view.transform = CGAffineTransform(translationX: 0, y: 36)
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut]) {
            library.view.alpha = 1
            library.view.transform = .identity
        } completion: { _ in
            library.didMove(toParent: self)
            library.endAppearanceTransition()
            self.isLibraryTransitioning = false
        }
    }

    /// The lock succeeded, so the camera is the screen that stays. The library,
    /// an open viewer, and anything presented from them are removed underneath
    /// the lock, which is still dismissing.
    func showCameraAfterUnlock() {
        let covering = overlays.filter { $0 !== appLockController }
        for controller in covering {
            overlays.removeAll { $0 === controller }
            closingOverlays.remove(ObjectIdentifier(controller))
            controller.willMove(toParent: nil)
            controller.beginAppearanceTransition(false, animated: false)
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
            controller.removeFromParent()
        }

        if let controller = videoController {
            controller.player?.pause()
            controller.willMove(toParent: nil)
            controller.beginAppearanceTransition(false, animated: false)
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
            controller.removeFromParent()
            videoController = nil
            onVideoClosed = nil
            clearLibraryMediaOnTV()
        }

        if let library = libraryController {
            library.dismiss(animated: false)
            library.willMove(toParent: nil)
            let stillVisible = library.view.window != nil && !library.view.isHidden
            if stillVisible {
                library.beginAppearanceTransition(false, animated: false)
            }
            library.view.removeFromSuperview()
            if stillVisible {
                library.endAppearanceTransition()
            }
            library.removeFromParent()
            libraryController = nil
        }

        isLibraryTransitioning = false
        if overlays.isEmpty { view.accessibilityElements = nil }
        displayRegistration?.isEnabled = true
        endLibraryPlayback()
        resumeCaptureSession()
        becomeFirstResponder()
    }

    func closeLibrary() {
        guard let library = libraryController, !isLibraryTransitioning, overlays.isEmpty else { return }
        isLibraryTransitioning = true
        library.willMove(toParent: nil)
        library.beginAppearanceTransition(false, animated: true)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn]) {
            library.view.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                library.view.transform = CGAffineTransform(translationX: 0, y: 36)
            }
        } completion: { _ in
            library.view.removeFromSuperview()
            library.endAppearanceTransition()
            library.removeFromParent()
            self.libraryController = nil
            self.isLibraryTransitioning = false
            self.displayRegistration?.isEnabled = true
            self.endLibraryPlayback()
            self.resumeCaptureSession()
            self.becomeFirstResponder()
            self.refreshInterfaceOrientation()
        }
    }

    func showOverlay(_ controller: UIViewController, animated: Bool = true) {
        guard let window = view.window else { return }
        overlays.append(controller)
        addChild(controller)
        controller.beginAppearanceTransition(true, animated: animated)
        controller.view.frame = view.convert(window.screen.bounds, from: window.screen.coordinateSpace)
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.accessibilityViewIsModal = true
        view.addSubview(controller.view)
        view.accessibilityElements = [controller.view as Any]
        refreshInterfaceOrientation()
        let finish = {
            controller.didMove(toParent: self)
            controller.endAppearanceTransition()
        }
        if animated {
            controller.view.alpha = 0
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 1 }, completion: { _ in finish() })
        } else {
            controller.view.alpha = 1
            finish()
        }
    }

    func closeOverlay(_ controller: UIViewController, animated: Bool = true, completion: (() -> Void)? = nil) {
        let identifier = ObjectIdentifier(controller)
        guard overlays.last === controller, !closingOverlays.contains(identifier) else { return }
        closingOverlays.insert(identifier)
        controller.willMove(toParent: nil)
        controller.beginAppearanceTransition(false, animated: animated)
        let finish = {
            controller.view.transform = .identity
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
            controller.removeFromParent()
            self.overlays.removeAll { $0 === controller }
            self.closingOverlays.remove(identifier)
            if let top = self.overlays.last {
                self.view.accessibilityElements = [top.view as Any]
            } else if let player = self.videoController {
                self.view.accessibilityElements = [player.view as Any]
            } else {
                self.view.accessibilityElements = nil
            }
            self.refreshInterfaceOrientation()
            completion?()
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 0 }, completion: { _ in finish() })
        } else {
            finish()
        }
    }

    func showLibraryVideo(_ controller: AVPlayerViewController, onClose: @escaping () -> Void,
                          animated: Bool = true, coveringOverlays: Bool = false) -> Bool {
        guard let library = libraryController, videoController == nil, coveringOverlays || overlays.isEmpty,
              !isLibraryTransitioning, let window = view.window else { return false }
        isLibraryTransitioning = true
        videoController = controller
        onVideoClosed = onClose
        library.beginAppearanceTransition(false, animated: false)
        library.view.isHidden = true
        library.endAppearanceTransition()

        addChild(controller)
        controller.beginAppearanceTransition(true, animated: animated)
        controller.view.frame = view.convert(window.screen.bounds, from: window.screen.coordinateSpace)
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controller.view)
        view.accessibilityElements = [controller.view as Any]
        if let libraryPlayer = controller as? LibraryPlayerViewController {
            libraryPlayer.onClose = { [weak self] in self?.closeLibraryVideo() }
        }
        if let player = controller.player {
            showLibraryVideoOnTV(player)
        }
        controller.view.layoutIfNeeded()
        let finish = {
            controller.didMove(toParent: self)
            controller.endAppearanceTransition()
            self.isLibraryTransitioning = false
            controller.player?.play()
        }
        if animated {
            controller.view.alpha = 0
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 1 }, completion: { _ in finish() })
        } else {
            controller.view.alpha = 1
            finish()
        }
        return true
    }

    func closeLibraryVideo(animated: Bool = true) {
        guard let controller = videoController, !isLibraryTransitioning else { return }
        isLibraryTransitioning = true
        controller.player?.pause()
        controller.willMove(toParent: nil)
        controller.beginAppearanceTransition(false, animated: animated)
        let finish = {
            self.view.accessibilityElements = nil
            controller.view.transform = .identity
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
            controller.removeFromParent()
            self.videoController = nil
            let onClose = self.onVideoClosed
            self.onVideoClosed = nil
            onClose?()
            self.clearLibraryMediaOnTV()
            self.libraryController?.beginAppearanceTransition(true, animated: false)
            self.libraryController?.view.isHidden = false
            self.libraryController?.endAppearanceTransition()
            self.isLibraryTransitioning = false
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 0 }, completion: { _ in finish() })
        } else {
            finish()
        }
    }

    @objc func flipClicked(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        flipCamera()
    }

    @IBAction func recordClicked(_ sender: UIButton) {
        ButtonHaptics.shared.play()
        toggleRecording(isNeedToSaveToFile: true)
    }

    func toggleRecording(isNeedToSaveToFile: Bool) {
        guard !isWarmingUp else { return }
        if writerQueue.sync(execute: { isRecording }) {
            stopRecording(isNeedToSaveToFile: isNeedToSaveToFile)
        } else {
            startRecording()
            showAlert("yes")
        }
    }

    @IBAction func qualityClicked(_ sender: UIButton) {
        ButtonHaptics.shared.play()
        guard !isWarmingUp else { return }
        guard !writerQueue.sync(execute: { isRecording }) else { return }
        let requested = captureQuality.toggled()
        captureQuality = requested
        showQualityTitleBriefly()
        qualityChangeID += 1
        let changeID = qualityChangeID
        sessionQueue.async { [weak self] in
            self?.applyCaptureQuality(requested, changeID: changeID)
        }
    }

    func installQualityTitle() {
        var config = qualityButton.configuration ?? .plain()
        config.title = nil
        qualityButton.configuration = config
        qualityTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        qualityButton.addSubview(qualityTitleLabel)
        NSLayoutConstraint.activate([
            qualityTitleLabel.centerXAnchor.constraint(equalTo: qualityButton.centerXAnchor),
            qualityTitleLabel.centerYAnchor.constraint(equalTo: qualityButton.centerYAnchor)
        ])
    }

    func showQualityTitleBriefly() {
        qualityTitleLabel.layer.removeAllAnimations()
        qualityTitleLabel.text = captureQuality.title
        qualityTitleLabel.alpha = 0
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.qualityTitleLabel.alpha = 1
        } completion: { finished in
            guard finished else { return }
            UIView.animate(withDuration: 0.25, delay: 1, options: [.curveEaseIn, .allowUserInteraction]) {
                self.qualityTitleLabel.alpha = 0
            }
        }
    }

    @IBAction func toogleZoomClicked(_ sender: UIButton) {
        ButtonHaptics.shared.play()
        guard let device = currentVideoInput?.device else { return }

        let nextZoom = currentZoom.next
        let zoom = min(nextZoom.rawValue, device.activeFormat.videoMaxZoomFactor)
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = zoom
            device.unlockForConfiguration()

            currentZoom = nextZoom
        } catch {
            print("Zoom error: \(error)")
        }
    }

    func showAlert(_ text: String) {
        switch text {
        case "yes":
            leftBottomView.backgroundColor = .green
        case "no":
            leftBottomView.backgroundColor = .red
        default: return
        }
        UIView.animate(withDuration: 0.5, delay: 0, options: .curveEaseInOut, animations: {
            self.leftBottomView.backgroundColor = .clear
        })

    }

    func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var size = MemoryLayout<kinfo_proc>.stride

        let result = sysctl(&mib, 4, &info, &size, nil, 0)
        guard result == 0 else { return false }

        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

}

enum CaptureQuality: Equatable {
    case uhd4K
    case hd1920

    var title: String {
        switch self {
        case .uhd4K:
            return "4K"
        case .hd1920:
            return "1920"
        }
    }

    func toggled() -> CaptureQuality {
        switch self {
        case .uhd4K:
            return .hd1920
        case .hd1920:
            return .uhd4K
        }
    }

    func preset(supports4K: Bool) -> AVCaptureSession.Preset {
        if self == .uhd4K, supports4K {
            return .hd4K3840x2160
        }
        return .hd1920x1080
    }
}

private enum ZoomLevel: CGFloat {
    case defaultZoom = 1.0
    case medium = 2.0
    case max = 4.0

    var next: ZoomLevel {
        switch self {
        case .defaultZoom:
            return .medium
        case .medium:
            return .max
        case .max:
            return .defaultZoom
        }
    }
}
