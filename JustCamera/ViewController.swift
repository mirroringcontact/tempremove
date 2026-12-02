//
//  ViewController.swift
//  JustCamera
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import UIKit
import AVFoundation
import CoreImage
import Photos
import AVKit
import Darwin
 
final class ViewController: UIViewController {
 
    @IBOutlet weak var darkView: UIView!
    @IBOutlet weak var videoView: UIView!
    @IBOutlet weak var leftBottomView: UIView!
    @IBOutlet weak var flipButton: UIButton!
    @IBOutlet weak var recordButton: UIButton!
    
    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private let videoOutputQueue = DispatchQueue(label: "camera.video.output.queue")
    private let audioOutputQueue = DispatchQueue(label: "camera.audio.output.queue")
    private let writerQueue = DispatchQueue(label: "camera.writer.queue")

    private var captureSession: AVCaptureSession!
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var previewRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewRotationObservation: NSKeyValueObservation?
    private var lastLandscapeOrientation: AVCaptureVideoOrientation = .landscapeRight
    private var lastLandscapePreviewAngle: CGFloat = 0

    private var tvRotationObservation: NSKeyValueObservation?
    private var displayRegistration: UISceneAccessoryRegistration?
    private weak var tvSurface: CameraDisplayView?
    // Accessed only on videoOutputQueue.
    private weak var tvRenderer: AVSampleBufferVideoRenderer?

    private var videoDataOutput: AVCaptureVideoDataOutput!
    private var audioDataOutput: AVCaptureAudioDataOutput!

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?

    private var currentCameraPosition: AVCaptureDevice.Position = .back
    private var isCameraSwitchPending = false
    private var isRecording = false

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
    private var currentZoom: ZoomLevel = .defaultZoom

    override func viewDidLoad() {
        super.viewDidLoad()
        setupRemoteControlEvents()
        setupCaptureSession()
        prepareWriterToSaveVideoToDiskWithoutDelay()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreviewOrientation()
        previewLayer?.frame = videoView.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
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

    @IBAction func flipClicked(_ sender: Any) {
        isCameraSwitchPending.toggle()
        guard !isCameraSwitchPending else { return }
        flipCamera()
    }

    @IBAction func recordClicked(_ sender: UIButton) {
        toggleRecording(isNeedToSaveToFile: true)
    }

    private func toggleRecording(isNeedToSaveToFile: Bool) {
        if isRecording {
            stopRecording(isNeedToSaveToFile: isNeedToSaveToFile)
        } else {
            startRecording()
            showAlert("yes")
        }
    }

    @IBAction func toogleZoomClicked(_ sender: UIButton) {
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
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetoothHFP, .allowBluetoothA2DP])
            try session.setActive(true)
            useBluetoothInputIfAvailable()
            observeAudioRouteChanges()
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
            self?.useBluetoothInputIfAvailable()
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
            }
        }
    }

    private func setupCaptureSession() {
        captureSession = AVCaptureSession()

        sessionQueue.async { [weak self] in
            guard let self else { return }

            self.setupAudioSession()
            self.captureSession.beginConfiguration()

//            if self.captureSession.canSetSessionPreset(.hd4K3840x2160) {
                self.captureSession.sessionPreset = .hd4K3840x2160
//            } else {
//                self.captureSession.sessionPreset = .hd1920x1080
//            }

            do {
                try self.configureVideoInput(position: self.currentCameraPosition)
                try self.configureAudioInput()
                self.configureVideoOutput()
                self.configureAudioOutput()
            } catch {
                print("Capture session setup failed: \(error)")
            }

            self.captureSession.commitConfiguration()

            DispatchQueue.main.async {
                self.previewLayer = AVCaptureVideoPreviewLayer(session: self.captureSession)
                self.previewLayer.backgroundColor = UIColor.black.cgColor
                self.previewLayer.videoGravity = .resizeAspectFill
                self.previewLayer.frame = self.videoView.bounds
                self.videoView.layer.addSublayer(self.previewLayer)
                self.updatePreviewOrientation()
                self.registerTVPreview()
            }

            self.captureSession.startRunning()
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
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("camera.mp4")

        try? FileManager.default.removeItem(at: url)

        outputURL = url
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        sessionStarted = false
        startTime = .zero
        recordingAdaptor = nil

//        if let connection = videoDataOutput.connection(with: .video) {
//            if connection.isVideoStabilizationSupported {
//                connection.preferredVideoStabilizationMode = .cinematic
//            }
//            captureSession.beginConfiguration()
//            captureSession.sessionPreset = .hd4K3840x2160
//            captureSession.commitConfiguration()
//        }
        isRecording = true
        print("Recording started → \(url.path)")
    }

    private func stopRecording(isNeedToSaveToFile: Bool) {
//        if let connection = videoDataOutput.connection(with: .video) {
//            if connection.isVideoStabilizationSupported {
//                connection.preferredVideoStabilizationMode = .standard
//            }
//            captureSession.beginConfiguration()
//            captureSession.sessionPreset = .hd1920x1080
//            captureSession.commitConfiguration()
//        }
        
        isRecording = false

        writerQueue.async { [weak self] in
            guard let self else { return }

            guard let writer = self.assetWriter else { return }

            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            writer.finishWriting { [weak self] in
                guard let self, let url = self.outputURL else { return }

                DispatchQueue.main.async {
                    if isNeedToSaveToFile {
                        self.saveVideoToPhotos(url: url) { error in
                            if let error {
                                print("Save error: \(error)")
                            } else {
                                print("Saved to Photos")
                            }
                            self.showAlert("no")
                        }
                    } else {
                        self.darkView.alpha = 0
                    }
//                    self.presentRecordedVideoPlayer(url: url)
                }
            }
        }
    }
    
    private func presentRecordedVideoPlayer(url: URL) {
        let player = AVPlayer(url: url)
        let playerVC = AVPlayerViewController()
        playerVC.player = player
        playerVC.allowsPictureInPicturePlayback = true
        playerVC.canStartPictureInPictureAutomaticallyFromInline = true

        playerVC.modalPresentationStyle = .pageSheet
        if let sheet = playerVC.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
        }

        present(playerVC, animated: true) {
            player.play()
        }
    }

    private func setupWriterIfNeeded(with videoBuffer: CMSampleBuffer) {
        guard assetWriter == nil, let outputURL else { return }

        do {
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

            let format = CMSampleBufferGetFormatDescription(videoBuffer)!
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            let width = Int(max(dimensions.width, dimensions.height))
            let height = Int(min(dimensions.width, dimensions.height))

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 12_000_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            print(">>> dimensions.width: \(dimensions.width), dimensions.height: \(dimensions.height)")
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
        guard isRecording else { return }
        let radians = -recordingRotation * .pi / 180 // Core Image uses a bottom-left origin.
        writerQueue.sync {
            setupWriterIfNeeded(with: sampleBuffer)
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
        guard isRecording else { return }

        writerQueue.async { [weak self] in
            guard let self else { return }
            guard self.sessionStarted,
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
    }

    func connectTVPreview(_ surface: CameraDisplayView) {
        tvSurface = surface
        let renderer = surface.displayLayer.sampleBufferRenderer
        videoOutputQueue.async { self.tvRenderer = renderer }
        updatePreviewOrientation()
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

    private func saveVideoToPhotos(url: URL, completion: @escaping (Error?) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    completion(NSError(
                        domain: "Photos",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Photo Library access denied"]
                    ))
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                request?.isHidden = true
            }) { _, error in
                DispatchQueue.main.async {
                    completion(error)
                }
            }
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
//        let alert = UIAlertController(
//            title: nil,
//            message: text,
//            preferredStyle: .alert
//        )
//
//        alert.addAction(UIAlertAction(title: "OK", style: .default))
//        present(alert, animated: true)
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
            if let renderer = tvRenderer {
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
