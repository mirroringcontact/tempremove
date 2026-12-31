import AVFoundation
import AVKit
import CoreImage
import UIKit

final class ViewController: UIViewController, UIGestureRecognizerDelegate {
    /// The lock screen is portrait, the library, its viewer and the editors may be either way, everything else is landscape.
    var allowsPortraitScreens: Bool { isLockScreenUp || isLibraryOnly || holdsPortraitUntilCovered }
    /// The code is accepted (the app is unlocked) a moment before the lock screen closes: until it has,
    /// the screen stays portrait, or the system spins it under the fading keypad.
    private var isLockScreenUp: Bool { isAppLocked || coordinator?.lockController != nil }
    /// A covered turn to landscape has begun but the black cover is not up yet: the screen stays portrait,
    /// or the system would spin it at once (after unlocking on launch, or closing a portrait library).
    private var holdsPortraitUntilCovered: Bool { isTurningCovered && !turnsInstantly }
    /// Alerts keep the shape of the library under them.
    private var isLibraryOnly: Bool {
        coordinator?.isLibraryOpen == true && coordinator?.overlays.allSatisfy {
            $0 is MediaViewerController || $0 is PhotoEditorViewController || $0 is VideoEditorViewController
                || $0 is AppAlertController
        } == true
    }
    /// Only the camera is on screen (an alert over it counts too).
    var showsOnlyCamera: Bool {
        !isAppLocked && coordinator?.isLibraryOpen != true
            && coordinator?.overlays.allSatisfy({ $0 is AppAlertController }) != false
    }
    /// The camera screen holds one landscape side: turning the phone to the other side flips the screen
    /// at once (`updateCameraFlip`) instead of the system's spinning rotation.
    var cameraFlipped = false
    private var isTurningCovered = false
    private var turnsInstantly = false
    /// Until this moment every turn of the screen is instant: set when the code is accepted,
    /// so the system never visibly spins the closing code screen.
    var instantTurnsUntil: Date?
    /// The status bar is hidden from the moment the code is accepted until the camera is out:
    /// otherwise the system visibly spins it while the screen turns to landscape.
    var hidesStatusBarForTurn = false {
        didSet { if oldValue != hidesStatusBarForTurn { setNeedsStatusBarAppearanceUpdate() } }
    }
    override var prefersStatusBarHidden: Bool { hidesStatusBarForTurn }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .none }
    private var afterInstantTurn: (() -> Void)?
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if isLockScreenUp || holdsPortraitUntilCovered { return .portrait }
        if isLibraryOnly { return .allButUpsideDown }
        if showsOnlyCamera, let current = view.window?.windowScene?.effectiveGeometry.interfaceOrientation,
           current.isLandscape {
            return current == .landscapeLeft ? .landscapeLeft : .landscapeRight
        }
        return .landscape
    }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        isAppLocked ? .portrait : .landscapeRight
    }

    @IBOutlet weak var darkView: UIView!
    @IBOutlet weak var videoView: UIView!
    @IBOutlet weak var leftBottomView: UIView!
    @IBOutlet weak var rightTopView: UIView!
    @IBOutlet weak var flipButton: UIButton!
    @IBOutlet weak var libraryButton: UIButton!
    @IBOutlet weak var recordButton: UIButton!
    @IBOutlet weak var qualityButton: UIButton!
    
    let videoOutputQueue = DispatchQueue(label: "camera.video.output.queue")
    let audioOutputQueue = DispatchQueue(label: "camera.audio.output.queue")

    var captureStateTask: Task<Void, Never>?
    /// Set once before capture starts; read on videoOutputQueue.
    nonisolated(unsafe) var frameSink = CameraFrameSink()
    var previewLayer: AVCaptureVideoPreviewLayer!
    /// Darkens the part of the preview outside the 16:9 frame, the only part that is recorded.
    /// Whether the dimming was hidden is remembered between launches.
    private static let dimHiddenKey = "cameraDimHidden"
    let recordingDim: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.isHidden = UserDefaults.standard.bool(forKey: ViewController.dimHiddenKey)
        return layer
    }()
    /// Filtered camera picture shown over the plain preview while the skin filter is on.
    let skinFilterLayer = AVSampleBufferDisplayLayer()
    let skinFilterLabel = UILabel()
    var skinSmoother: SkinSmoother { environment.skinSmoother }
    /// Invisible button in the top right corner: a long press hides or shows the dimming. Recording and TV do not change.
    private let dimToggleButton = UIButton(type: .custom)
    var previewRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    var previewRotationObservation: NSKeyValueObservation?
    var lastLandscapeOrientation: AVCaptureVideoOrientation = .landscapeRight
    var lastLandscapePreviewAngle: CGFloat = 0
    /// Turn of the recorded picture (always landscape); the TV may differ while the phone is upright.
    var recordingRotationDegrees: CGFloat = 0
    /// The phone is held upright while the camera stays landscape: the dimming shows the TV's level band.
    var isPhoneUpright = false

    var tvRotationObservation: NSKeyValueObservation?
    /// Injected by SceneDelegate before the view loads.
    var environment: AppEnvironment!
    /// Owns navigation; held by SceneDelegate.
    weak var coordinator: AppCoordinator?
    var access: AccessSession { environment.access }
    /// Before SceneDelegate injects the environment the app counts as locked.
    var isAppLocked: Bool { environment?.access.isLocked ?? true }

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
        view.backgroundColor = .black
        videoView.backgroundColor = .black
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
        installDimToggleButton()
        setupRemoteControlEvents()
        installQualityTitle()
        installSkinFilter()
        setupCaptureSession()
    }

    /// Turns the whole screen 180° at once when the phone is held on the other landscape side than the
    /// interface. Only on the camera: the library and editors rotate the usual way.
    func updateCameraFlip() {
        let interface = view.window?.windowScene?.effectiveGeometry.interfaceOrientation
        let flipped = showsOnlyCamera && interface?.isLandscape == true
            && lastLandscapeOrientation.rawValue != interface?.rawValue
        guard flipped != cameraFlipped else { return }
        cameraFlipped = flipped
        UIView.performWithoutAnimation {
            view.transform = flipped ? CGAffineTransform(rotationAngle: .pi) : .identity
        }
        // The preview angle includes the flip: without this it keeps the old 180° and the picture is upside down.
        updatePreviewOrientation()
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
        previewLayer?.frame = videoView.bounds
        updateRecordingDim()
        CATransaction.commit()
        layoutSkinFilterLayer()
        let size = videoView.bounds.size
        if size.width > 1, size.height > 1 {
            recorder.setViewAspect(size.width / size.height)
            display.recordingViewAspect = size.width / size.height
        }
    }

    /// Aspect of the recorded picture: 16:9, or 9:16 when the camera frame is turned a quarter.
    private var recordedPictureAspect: CGFloat {
        let swapsAxes = abs(Int((recordingRotationDegrees / 90).rounded())) % 2 == 1
        return swapsAxes ? 9.0 / 16.0 : 16.0 / 9.0
    }

    /// While the portrait library is swiped away, the dimming would turn the camera under it into thin bars.
    func setRecordingDimSuppressed(_ suppressed: Bool) {
        recordingDim.isHidden = suppressed || UserDefaults.standard.bool(forKey: Self.dimHiddenKey)
    }

    func updateRecordingDim() {
        // A standalone layer animates every change by itself; on a turn the dimming must just take its new shape.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let bounds = videoView.bounds
        recordingDim.frame = bounds
        recordingDim.fillRule = .evenOdd
        recordingDim.fillColor = UIColor.black.withAlphaComponent(0.5).cgColor
        let frame = isPhoneUpright
            ? RecordingFrameSize.uprightFrame(in: bounds)
            : RecordingFrameSize.frame(in: bounds, aspect: recordedPictureAspect)
        let path = UIBezierPath(rect: bounds)
        path.append(UIBezierPath(rect: frame))
        recordingDim.path = path.cgPath
    }

    func refreshInterfaceOrientation() {
        updateCameraFlip()
        // Asked after a covered turn has started, so the system does not spin the screen before the cover is up.
        defer { setNeedsUpdateOfSupportedInterfaceOrientations() }
        guard let scene = view.window?.windowScene else { return }
        let current = scene.effectiveGeometry.interfaceOrientation
        if isAppLocked {
            guard !current.isPortrait else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            return
        }
        if isLibraryOnly || isTurningCovered { return }
        _ = turnToLandscapeCovered()
    }

    /// The camera only exists in landscape, so coming back from portrait turns the screen: a black cover
    /// fades in, `whileCovered` runs, the screen turns at once (no system spin) and the cover fades out.
    /// Returns false, without running `whileCovered`, when the screen is not portrait.
    func turnToLandscapeCovered(showingCover: Bool = true, whileCovered: (() -> Void)? = nil) -> Bool {
        guard !isAppLocked, !isTurningCovered, let window = view.window, let scene = window.windowScene,
              scene.effectiveGeometry.interfaceOrientation.isPortrait else { return false }
        isTurningCovered = true
        let cover = UIView(frame: window.bounds)
        cover.backgroundColor = .black
        cover.alpha = 0
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if showingCover { window.addSubview(cover) }
        UIView.animate(withDuration: showingCover ? 0.15 : 0, delay: 0, options: [.curveEaseOut]) {
            cover.alpha = 1
        } completion: { [weak self] _ in
            whileCovered?()
            guard let self else { return cover.removeFromSuperview() }
            var revealed = false
            let reveal = { [weak self] in
                guard !revealed else { return }
                revealed = true
                self?.isTurningCovered = false
                self?.turnsInstantly = false
                self?.hidesStatusBarForTurn = false
                // Now landscape: lock the camera to this side.
                self?.updateCameraFlip()
                self?.setNeedsUpdateOfSupportedInterfaceOrientations()
                UIView.animate(withDuration: 0.25, delay: 0.05, options: [.curveEaseIn]) {
                    cover.alpha = 0
                } completion: { _ in cover.removeFromSuperview() }
            }
            afterInstantTurn = reveal
            turnsInstantly = true
            setNeedsUpdateOfSupportedInterfaceOrientations()
            let current = scene.effectiveGeometry.interfaceOrientation
            let mask = landscapeMaskAfterPortrait(device: UIDevice.current.orientation, interface: current)
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in DispatchQueue.main.async(execute: reveal) }
            // If the turn never reports back, the cover still goes away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: reveal)
        }
        return true
    }

    /// The turn behind the cover happens at once, without the system's spinning animation.
    override func viewWillTransition(to size: CGSize, with transition: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: transition)
        // The lock screen's own turn to portrait (back from the background in landscape) is instant too.
        let instant = turnsInstantly || isAppLocked || (instantTurnsUntil.map { Date() < $0 } ?? false)
        if instant { UIView.setAnimationsEnabled(false) }
        transition.animate(alongsideTransition: nil) { [weak self] _ in
            if instant { UIView.setAnimationsEnabled(true) }
            // The camera holds the side the screen has just turned to: the mask asked before the turn
            // (both landscape sides) must be asked again, or the system spins the camera on the next flip.
            self?.updateCameraFlip()
            self?.setNeedsUpdateOfSupportedInterfaceOrientations()
            guard instant else { return }
            self?.afterInstantTurn?()
            self?.afterInstantTurn = nil
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        endLibraryPlayback()
        resumeCaptureSession()
        coordinator?.cameraDidAppear()
    }

    func stopRecordingForBackground() {
        if recorder.isRecording {
            stopRecording(isNeedToSaveToFile: true)
        }
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func remoteControlReceived(with event: UIEvent?) {
        guard event?.type == .remoteControl else { return }

        switch event?.subtype {
        case .remoteControlPlay, .remoteControlPause, .remoteControlTogglePlayPause:
            // Headphone buttons never start a recording while the app is locked.
            guard !isAppLocked || recorder.isRecording else { return }
            toggleRecording(isNeedToSaveToFile: true)
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UILongPressGestureRecognizer,
              gestureRecognizer.view === libraryButton || gestureRecognizer.view === flipButton
                || gestureRecognizer.view === dimToggleButton else { return true }
        ButtonHaptics.shared.play()
        return true
    }

    @objc func openLibraryClicked(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, !isAppLocked else { return }
        coordinator?.presentLibrary()
    }

    private func installDimToggleButton() {
        dimToggleButton.backgroundColor = .clear
        dimToggleButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimToggleButton)
        NSLayoutConstraint.activate([
            dimToggleButton.topAnchor.constraint(equalTo: view.topAnchor),
            dimToggleButton.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimToggleButton.widthAnchor.constraint(equalToConstant: 168),
            dimToggleButton.heightAnchor.constraint(equalToConstant: 168)
        ])
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(dimToggleHeld(_:)))
        hold.minimumPressDuration = 1
        hold.delegate = self
        hold.delaysTouchesBegan = false
        dimToggleButton.addGestureRecognizer(hold)
    }

    @objc private func dimToggleHeld(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        recordingDim.isHidden.toggle()
        UserDefaults.standard.set(recordingDim.isHidden, forKey: Self.dimHiddenKey)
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
        if recorder.isRecording {
            stopRecording(isNeedToSaveToFile: isNeedToSaveToFile)
        } else if startRecording() {
            showAlert("yes")
        }
    }

    @IBAction func qualityClicked(_ sender: UIButton) {
        ButtonHaptics.shared.play()
        guard !recorder.isRecording else { return }
        let requested = captureQuality.toggled()
        captureQuality = requested
        showQualityTitleBriefly()
        qualityChangeID += 1
        let changeID = qualityChangeID
        capture.setQuality(requested) { [weak self] applied in
            guard let self, changeID == qualityChangeID else { return }
            let corrected = captureQuality != applied
            captureQuality = applied
            if corrected {
                showQualityTitleBriefly()
            }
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
        capture.cycleZoom()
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
