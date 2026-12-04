//
//  ViewController.swift
//  JustCamera
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import UIKit
import AVFoundation
import CoreImage
import AVKit
import Darwin
 
final class ViewController: UIViewController, UIGestureRecognizerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    @IBOutlet weak var darkView: UIView!
    @IBOutlet weak var videoView: UIView!
    @IBOutlet weak var leftBottomView: UIView!
    @IBOutlet weak var rightTopView: UIView!
    @IBOutlet weak var flipButton: UIButton!
    @IBOutlet weak var libraryButton: UIButton!
    @IBOutlet weak var recordButton: UIButton!
    
    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private let videoOutputQueue = DispatchQueue(label: "camera.video.output.queue")
    private let audioOutputQueue = DispatchQueue(label: "camera.audio.output.queue")
    private let writerQueue = DispatchQueue(label: "camera.writer.queue")

    private var captureSession: AVCaptureSession!
    // Accessed on sessionQueue.
    private var isLibraryPlaybackActive = false
    private var didSuspendCaptureForPlayback = false
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var previewRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewRotationObservation: NSKeyValueObservation?
    private var lastLandscapeOrientation: AVCaptureVideoOrientation = .landscapeRight
    private var lastLandscapePreviewAngle: CGFloat = 0

    private var tvRotationObservation: NSKeyValueObservation?
    private var displayRegistration: UISceneAccessoryRegistration?
    private var libraryController: VideoLibraryViewController?
    private var isAppLocked = true
    private var backgroundedAt: Date?
    private weak var appLockController: LibraryPasswordController?
    private let lockAfterBackground: TimeInterval = 5
    private var overlays: [UIViewController] = []
    private var closingOverlays: Set<ObjectIdentifier> = []
    private var videoController: AVPlayerViewController?
    private var onVideoClosed: (() -> Void)?
    private var isLibraryTransitioning = false
    private weak var tvSurface: CameraDisplayView?
    private var tvPhotoImage: UIImage?
    private var tvPhotoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var tvVideoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var tvVideoQuarterTurns = 0
    private weak var tvPlayer: AVPlayer?
    private var savedOverscan: UIScreen.OverscanCompensation?
    // Accessed only on videoOutputQueue.
    private weak var tvRenderer: AVSampleBufferVideoRenderer?
    // Accessed only on videoOutputQueue.
    private var tvShowsLibraryMedia = false

    private var videoDataOutput: AVCaptureVideoDataOutput!
    private var audioDataOutput: AVCaptureAudioDataOutput!

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?

    private var currentCameraPosition: AVCaptureDevice.Position = .back
    private var isRecording = false
    private var isWarmingUp = true

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var outputURL: URL?

    private var sessionStarted = false
    private var startTime: CMTime = .zero
    private let recordingContext = CIContext(options: [.cacheIntermediates: false])
    private var recordingAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    // Read and written on videoOutputQueue so each frame gets its own angle.
    private var recordingRotation: CGFloat = 0
    // Width / height of the on-screen preview. The saved frame uses this aspect so it keeps the full screen width.
    private var recordingPixelAspect: CGFloat = 16.0 / 9.0
    private var currentZoom: ZoomLevel = .defaultZoom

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
        setupCaptureSession()
        self.prepareWriterToSaveVideoToDiskWithoutDelay()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreviewOrientation()
        layoutCameraPreview()
        LayoutDiagnostics.view(view, label: "Camera.root")
        LayoutDiagnostics.view(videoView, label: "Camera.videoView")
        if let previewLayer { LayoutDiagnostics.layer(previewLayer, label: "Camera.previewLayer") }
    }

    private func layoutCameraPreview() {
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

    private func presentAppLockIfNeeded() {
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

    @objc private func openLibraryClicked(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, libraryController == nil, !isAppLocked,
              !isLibraryTransitioning, overlays.isEmpty,
              view.window != nil else { return }
        presentLibrary()
    }

    private func presentLibrary() {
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
            LayoutDiagnostics.view(library.view, label: "Library.container.opened")
        }
    }

    /// The lock succeeded, so the camera is the screen that stays. The library,
    /// an open viewer, and anything presented from them are removed underneath
    /// the lock, which is still dismissing.
    private func showCameraAfterUnlock() {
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

    private func closeLibrary() {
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
            LayoutDiagnostics.view(controller.view, label: "Player.onCameraRoot")
            LayoutDiagnostics.player(controller)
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

    @objc private func flipClicked(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        flipCamera()
    }

    @IBAction func recordClicked(_ sender: UIButton) {
        ButtonHaptics.shared.play()
        toggleRecording(isNeedToSaveToFile: true)
    }

    private func toggleRecording(isNeedToSaveToFile: Bool) {
        guard !isWarmingUp else { return }
        if writerQueue.sync(execute: { isRecording }) {
            stopRecording(isNeedToSaveToFile: isNeedToSaveToFile)
        } else {
            startRecording()
            showAlert("yes")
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

    private func setupAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .videoRecording,
                                    options: [.allowBluetoothHFP, .allowBluetoothA2DP, .allowAirPlay])
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true)
            useBluetoothInputIfAvailable()
        } catch {
            print("Audio session setup error: \(error)")
        }
    }

    private func setupRemoteControlEvents() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    private func observeAudioRouteChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(audioRouteChanged),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(audioRouteChanged),
            name: AVAudioSession.availableInputsChangeNotification,
            object: nil
        )
    }

    @objc
    private func audioRouteChanged() {
        sessionQueue.async { [weak self] in
            guard let self, !self.isLibraryPlaybackActive else { return }
            self.useBluetoothInputIfAvailable()
        }
    }

    private func useBluetoothInputIfAvailable() {
        let session = AVAudioSession.sharedInstance()

        guard let bluetoothInput = session.availableInputs?.first(where: isAirPodsPort) else {
//            print("Bluetooth input is not available. Current route: \(session.currentRoute)")
            return
        }

        do {
            try session.setPreferredInput(bluetoothInput)
            print("Using Bluetooth input: \(bluetoothInput)")
        } catch {
            print("Preferred Bluetooth input error: \(error)")
        }
    }

    private func isAirPodsPort(_ port: AVAudioSessionPortDescription) -> Bool {
        port.portName.localizedCaseInsensitiveContains("AirPods") ||
        port.portType == .bluetoothA2DP ||
        port.portType == .bluetoothHFP ||
        port.portType == .bluetoothLE
    }

    private func prepareWriterToSaveVideoToDiskWithoutDelay() {
        /*
         Когда первый раз запускаешь запись в файл происходит пролагивание и первые пара секунд видео не записываются.
         Поэтому со старта аплика запускают запись и тут же останавливаю чтобы следующий файл сразу записывался нормально
         */
        darkView.alpha = 0.8
        let delay = DispatchTime.now() + .seconds(isDebuggerAttached() ? 2 : 0)
        DispatchQueue.main.asyncAfter(deadline: delay) { // Можно убрать тут задержку, она нужна чтобы работало когда дебажишь
            self.startRecording()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.stopRecording(isNeedToSaveToFile: false)
                // Finishing the warm-up file must not keep the camera covered.
                self.darkView.alpha = 0
                self.isWarmingUp = false
            }
        }
    }

    private func setupCaptureSession() {
        captureSession = AVCaptureSession()
        NotificationCenter.default.addObserver(
            self, selector: #selector(resumeCaptureSession),
            name: AVCaptureSession.interruptionEndedNotification, object: captureSession
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(resumeCaptureSession),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureSessionFailed(_:)),
            name: AVCaptureSession.runtimeErrorNotification, object: captureSession
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureSessionInterrupted(_:)),
            name: AVCaptureSession.wasInterruptedNotification, object: captureSession
        )

        sessionQueue.async { [weak self] in
            guard let self else { return }

            self.setupAudioSession()
            self.captureSession.beginConfiguration()

            if self.captureSession.canSetSessionPreset(.hd4K3840x2160) {
                self.captureSession.sessionPreset = .hd4K3840x2160
            } else {
                self.captureSession.sessionPreset = .hd1920x1080
            }

            do {
                try self.configureVideoInput(position: self.currentCameraPosition)
                try self.configureAudioInput()
                self.configureVideoOutput()
                self.configureAudioOutput()
            } catch {
                self.captureSession.commitConfiguration()
                DispatchQueue.main.async {
                    self.isWarmingUp = false
                    self.presentRecordingError(error)
                }
                return
            }

            self.captureSession.commitConfiguration()

            DispatchQueue.main.async {
                self.previewLayer = AVCaptureVideoPreviewLayer(session: self.captureSession)
                self.previewLayer.backgroundColor = UIColor.black.cgColor
                self.previewLayer.videoGravity = .resizeAspectFill
                self.layoutCameraPreview()
                self.videoView.layer.addSublayer(self.previewLayer)
                self.updatePreviewOrientation()
                self.registerTVPreview()
            }

            self.captureSession.startRunning()
            DispatchQueue.main.async {
                if !self.captureSession.isRunning {
                    self.isWarmingUp = false
                    self.presentRecordingError(NSError(domain: "Camera", code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "Не удалось запустить камеру. Проверьте разрешения камеры и микрофона в настройках iPhone."]))
                }
            }
        }
    }

    func beginLibraryPlayback(completion: @escaping (Error?) -> Void) {
        sessionQueue.async {
            self.isLibraryPlaybackActive = true
            let isRecording = self.writerQueue.sync { self.isRecording }
            self.didSuspendCaptureForPlayback = !isRecording
            do {
                let audio = AVAudioSession.sharedInstance()
                if isRecording {
                    try audio.setCategory(.playAndRecord, mode: .videoRecording,
                                          options: [.allowBluetoothHFP, .allowBluetoothA2DP, .allowAirPlay])
                } else {
                    self.captureSession.stopRunning()
                    try audio.setCategory(.playback, mode: .moviePlayback)
                }
                try audio.setActive(true)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                self.endLibraryPlayback()
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    func endLibraryPlayback() {
        sessionQueue.async {
            guard self.isLibraryPlaybackActive else { return }
            self.isLibraryPlaybackActive = false
            guard self.didSuspendCaptureForPlayback else { return }
            self.didSuspendCaptureForPlayback = false
            self.setupAudioSession()
            if !self.captureSession.isRunning && !self.captureSession.isInterrupted {
                self.captureSession.startRunning()
            }
        }
    }

    @objc private func resumeCaptureSession() {
        sessionQueue.async { [weak self] in
            guard let self, !self.isLibraryPlaybackActive, self.currentVideoInput != nil,
                  !self.captureSession.isRunning,
                  !self.captureSession.isInterrupted else { return }
            self.captureSession.startRunning()
        }
    }

    @objc private func captureSessionFailed(_ notification: Notification) {
        guard let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError else { return }
        if error.code == .mediaServicesWereReset {
            resumeCaptureSession()
        } else {
            DispatchQueue.main.async {
                self.darkView.alpha = 0
                self.presentRecordingError(error)
            }
        }
    }

    @objc private func captureSessionInterrupted(_ notification: Notification) {
        guard let value = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber,
              let reason = AVCaptureSession.InterruptionReason(rawValue: value.intValue) else { return }
        print("Capture session interrupted: \(reason)")
        // Background interruptions end automatically when the app becomes active.
        if reason == .videoDeviceNotAvailableInBackground { return }
        DispatchQueue.main.async {
            guard self.viewIfLoaded?.window != nil, self.libraryController == nil, self.overlays.isEmpty else { return }
            let error = NSError(domain: "Camera", code: value.intValue,
                userInfo: [NSLocalizedDescriptionKey: "Камера временно недоступна. Причина прерывания: \(reason)."])
            self.presentRecordingError(error)
        }
    }

    private func configureVideoInput(position: AVCaptureDevice.Position) throws {
        guard let camera = camera(for: position) else {
            throw NSError(domain: "Camera", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Camera not found"
            ])
        }

        let input = try AVCaptureDeviceInput(device: camera)

        if let currentVideoInput {
            captureSession.removeInput(currentVideoInput)
        }

        guard captureSession.canAddInput(input) else {
            throw NSError(domain: "Camera", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "Cannot add video input"
            ])
        }

        captureSession.addInput(input)
        currentVideoInput = input
    }

    private func configureAudioInput() throws {
        guard let microphone = AVCaptureDevice.default(for: .audio) else {
            throw NSError(domain: "Audio", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Microphone not found"
            ])
        }

        let input = try AVCaptureDeviceInput(device: microphone)

        guard captureSession.canAddInput(input) else {
            throw NSError(domain: "Audio", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "Cannot add audio input"
            ])
        }

        captureSession.addInput(input)
        currentAudioInput = input
    }

    private func configureVideoOutput() {
        videoDataOutput = AVCaptureVideoDataOutput()
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoDataOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)

        guard captureSession.canAddOutput(videoDataOutput) else {
            print("Cannot add video output")
            return
        }

        captureSession.addOutput(videoDataOutput)
    }

    private func configureAudioOutput() {
        audioDataOutput = AVCaptureAudioDataOutput()
        audioDataOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)

        guard captureSession.canAddOutput(audioDataOutput) else {
            print("Cannot add audio output")
            return
        }

        captureSession.addOutput(audioDataOutput)
    }

    private func camera(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        ).devices

        return devices.first { $0.position == position }
    }

    @objc
    private func flipCamera() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            self.captureSession.beginConfiguration()

            let newPosition: AVCaptureDevice.Position = self.currentCameraPosition == .back ? .front : .back

            do {
                try self.configureVideoInput(position: newPosition)
                self.currentCameraPosition = newPosition

                if let connection = self.videoDataOutput?.connection(with: .video),
                   connection.isVideoMirroringSupported {
                    connection.videoOrientation = .landscapeRight
                    connection.isVideoMirrored = (newPosition == .front)
                }
            } catch {
                print("Flip camera error: \(error)")
            }

            self.captureSession.commitConfiguration()

            DispatchQueue.main.async {
                self.updatePreviewOrientation()
            }
        }
    }

    private func startRecording() {
        do {
            let url = try VideoLibrary.recordingURL()
            writerQueue.sync {
                outputURL = url
                assetWriter = nil
                videoInput = nil
                audioInput = nil
                sessionStarted = false
                startTime = .zero
                recordingAdaptor = nil
                isRecording = true
            }
        } catch {
            darkView.alpha = 0
            isWarmingUp = false
            presentRecordingError(error)
        }
    }

    private func stopRecording(isNeedToSaveToFile: Bool) {
        writerQueue.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.isRecording = false
            guard let url = self.outputURL else { return }
            let writer = self.assetWriter
            self.outputURL = nil
            self.assetWriter = nil

            guard let writer, writer.status == .writing else {
                writer?.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async {
                    if isNeedToSaveToFile {
                        self.presentRecordingError(NSError(domain: "Recording", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Не удалось записать видео. Попробуйте ещё раз."]))
                    } else {
                        self.darkView.alpha = 0
                        self.isWarmingUp = false
                    }
                }
                return
            }

            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()
            writer.finishWriting {
                do {
                    guard writer.status == .completed else {
                        throw writer.error ?? NSError(domain: "Recording", code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "Не удалось завершить запись видео."])
                    }
                    if isNeedToSaveToFile {
                        try VideoLibrary.save(url)
                    } else {
                        try FileManager.default.removeItem(at: url)
                    }
                    DispatchQueue.main.async {
                        if isNeedToSaveToFile {
                            self.showAlert("no")
                        } else {
                            self.darkView.alpha = 0
                            self.isWarmingUp = false
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.darkView.alpha = 0
                        self.isWarmingUp = false
                        self.presentRecordingError(error)
                    }
                }
            }
        }
    }

    private func presentRecordingError(_ error: Error) {
        let alert = AppAlertController(title: "Ошибка записи", message: error.localizedDescription)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        showOverlay(alert)
    }

    private func setupWriterIfNeeded(with videoBuffer: CMSampleBuffer, previewAspect: CGFloat, rotationRadians: CGFloat) {
        guard assetWriter == nil, let outputURL else { return }

        do {
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

            let format = CMSampleBufferGetFormatDescription(videoBuffer)!
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            let swapsAxes = abs(Int((rotationRadians / (.pi / 2)).rounded())) % 2 == 1
            let orientedWidth = CGFloat(swapsAxes ? dimensions.height : dimensions.width)
            let orientedHeight = CGFloat(swapsAxes ? dimensions.width : dimensions.height)
            let aspect = max(previewAspect, 0.01)
            var width = Int(orientedWidth.rounded())
            var height = Int((CGFloat(width) / aspect).rounded())
            if CGFloat(height) > orientedHeight {
                height = Int(orientedHeight.rounded())
                width = Int((CGFloat(height) * aspect).rounded())
            }
            width = max(2, width & ~1)
            height = max(2, height & ~1)

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 12_000_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vInput, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ])

            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44_100,
                AVEncoderBitRateKey: 128_000
            ]

            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true

            if writer.canAdd(vInput) { writer.add(vInput) }
            if writer.canAdd(aInput) { writer.add(aInput) }

            assetWriter = writer
            recordingAdaptor = adaptor
            videoInput = vInput
            audioInput = aInput
        } catch {
            print("Writer setup error: \(error)")
        }
    }

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        let radians = -recordingRotation * .pi / 180 // Core Image uses a bottom-left origin.
        let previewAspect = recordingPixelAspect
        writerQueue.sync {
            guard isRecording else { return }
            setupWriterIfNeeded(with: sampleBuffer, previewAspect: previewAspect, rotationRadians: radians)
            guard let writer = self.assetWriter,
                  let input = self.videoInput else { return }

            if !self.sessionStarted {
                self.startTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                writer.startWriting()
                writer.startSession(atSourceTime: self.startTime)
                self.sessionStarted = true
            }
            guard writer.status == .writing else { return }
            guard input.isReadyForMoreMediaData,
                  let source = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let adaptor = recordingAdaptor,
                  let pool = adaptor.pixelBufferPool else { return }
            var destination: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
                  let destination else { return }
            let target = CGSize(width: CVPixelBufferGetWidth(destination), height: CVPixelBufferGetHeight(destination))
            let image = CIImage(cvPixelBuffer: source)
            let rotation = CGAffineTransform(rotationAngle: radians)
            let required = CGRect(origin: .zero, size: target).applying(rotation.inverted()).size
            let scale = max(required.width / image.extent.width, required.height / image.extent.height)
            let transform = CGAffineTransform(translationX: target.width / 2, y: target.height / 2)
                .rotated(by: radians)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -image.extent.midX, y: -image.extent.midY)
            let frame = image.transformed(by: transform).cropped(to: CGRect(origin: .zero, size: target))
            recordingContext.render(frame, to: destination)
            if !adaptor.append(destination, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) {
                print("Recording frame append failed: \(String(describing: writer.error))")
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        writerQueue.async { [weak self] in
            guard let self else { return }
            guard self.isRecording, self.sessionStarted,
                  let writer = self.assetWriter,
                  let input = self.audioInput,
                  writer.status == .writing else { return }

            if input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }
    }

    private func registerTVPreview() {
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController = self
        let config = UISceneConfiguration()
        config.delegateClass = CameraDisplayDelegate.self
        displayRegistration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: config))
        displayRegistration?.isEnabled = libraryController == nil
    }

    func connectTVPreview(_ surface: CameraDisplayView) {
        tvSurface = surface
        let renderer = surface.displayLayer.sampleBufferRenderer
        videoOutputQueue.async { self.tvRenderer = renderer }
        if tvPhotoImage != nil || tvPlayer != nil {
            applyLibraryMediaOnTV()
        }
        updatePreviewOrientation()
    }

    func disconnectTVPreview() {
        tvSurface = nil
        savedOverscan = nil
        videoOutputQueue.async { self.tvRenderer = nil }
    }

    func showLibraryPhotoOnTV(_ image: UIImage) {
        tvPhotoImage = image
        tvPhotoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        tvPlayer = nil
        presentLibraryMediaOnTV()
    }

    func updateLibraryPhotoViewport(_ normalized: CGRect) {
        guard tvPhotoImage != nil else { return }
        tvPhotoViewport = normalized
        tvSurface?.setPhotoViewport(normalized)
    }

    func showLibraryVideoOnTV(_ player: AVPlayer) {
        tvPlayer = player
        tvVideoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        tvVideoQuarterTurns = 0
        tvPhotoImage = nil
        presentLibraryMediaOnTV()
    }

    func updateLibraryVideoViewport(_ normalized: CGRect) {
        guard tvPlayer != nil else { return }
        tvVideoViewport = normalized
        tvSurface?.setVideoViewport(normalized)
    }

    func updateLibraryVideoRotation(_ quarterTurns: Int) {
        guard tvPlayer != nil else { return }
        tvVideoQuarterTurns = quarterTurns
        tvSurface?.setVideoRotation(quarterTurns)
    }

    func clearLibraryMediaOnTV() {
        tvPhotoImage = nil
        tvPhotoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        tvVideoViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        tvVideoQuarterTurns = 0
        tvPlayer = nil
        restoreTVOverscan()
        videoOutputQueue.sync { self.tvShowsLibraryMedia = false }
        if libraryController != nil {
            displayRegistration?.isEnabled = false
        } else {
            tvSurface?.showCamera()
        }
    }

    private func presentLibraryMediaOnTV() {
        videoOutputQueue.sync { self.tvShowsLibraryMedia = true }
        displayRegistration?.isEnabled = true
        applyLibraryMediaOnTV()
    }

    private func applyLibraryMediaOnTV() {
        guard let tvSurface else { return }
        if let screen = tvSurface.window?.screen {
            if savedOverscan == nil {
                savedOverscan = screen.overscanCompensation
            }
            // Visible TV area, so aspect-fit uses the full height and is not clipped by overscan.
            screen.overscanCompensation = .insetBounds
        }
        if let tvPhotoImage {
            tvSurface.showPhoto(tvPhotoImage)
            tvSurface.setPhotoViewport(tvPhotoViewport)
        } else if let tvPlayer {
            tvSurface.showVideo(tvPlayer)
            tvSurface.setVideoRotation(tvVideoQuarterTurns)
            tvSurface.setVideoViewport(tvVideoViewport)
        }
    }

    private func restoreTVOverscan() {
        guard let savedOverscan else { return }
        tvSurface?.window?.screen.overscanCompensation = savedOverscan
        self.savedOverscan = nil
    }

    private func updatePreviewOrientation() {
        guard let connection = previewLayer?.connection,
              let cameraInput = connection.inputPorts.first(where: { $0.mediaType == .video })?.input as? AVCaptureDeviceInput else { return }

        if previewRotationCoordinator?.device !== cameraInput.device {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: cameraInput.device, previewLayer: previewLayer)
            previewRotationCoordinator = coordinator
            lastLandscapePreviewAngle = coordinator.videoRotationAngleRelative(toDeviceOrientation: lastLandscapeOrientation)
            previewRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, _ in
                self?.updatePreviewOrientation()
            }
            tvRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, _ in
                self?.updatePreviewOrientation()
            }
        }

        guard let coordinator = previewRotationCoordinator else { return }
        let captureAngle = coordinator.videoRotationAngleForHorizonLevelCapture
        let landscapeRightAngle = coordinator.videoRotationAngleRelative(toDeviceOrientation: .landscapeRight)
        let landscapeLeftAngle = coordinator.videoRotationAngleRelative(toDeviceOrientation: .landscapeLeft)
        let relativeAngle = captureAngle - landscapeRightAngle
        let normalizedAngle = (relativeAngle.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        if normalizedAngle < 45 || normalizedAngle > 315 {
            lastLandscapeOrientation = .landscapeRight
            lastLandscapePreviewAngle = (coordinator.videoRotationAngleForHorizonLevelPreview / 90).rounded() * 90
        } else if normalizedAngle > 135 && normalizedAngle < 225 {
            lastLandscapeOrientation = .landscapeLeft
            lastLandscapePreviewAngle = (coordinator.videoRotationAngleForHorizonLevelPreview / 90).rounded() * 90
        }
        let previewAngle = (lastLandscapePreviewAngle.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        if connection.videoRotationAngle != previewAngle,
           connection.isVideoRotationAngleSupported(previewAngle) {
            connection.videoRotationAngle = previewAngle
        }
        let captureRotation = lastLandscapeOrientation == .landscapeRight
            ? landscapeRightAngle : landscapeLeftAngle
        if let output = videoDataOutput.connection(with: .video) {
            let remainingRotation = captureRotation - output.videoRotationAngle
            let degrees = output.isVideoMirrored ? -remainingRotation : remainingRotation
            tvSurface?.rotationDegrees = degrees
            videoOutputQueue.async { self.recordingRotation = degrees }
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

extension ViewController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }

        if output === videoDataOutput {
            if !tvShowsLibraryMedia, let renderer = tvRenderer {
                if renderer.requiresFlushToResumeDecoding { renderer.flush() }
                if renderer.isReadyForMoreMediaData { renderer.enqueue(sampleBuffer) }
            }
            handleVideo(sampleBuffer)
        } else if output === audioDataOutput {
            handleAudio(sampleBuffer)
        }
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
