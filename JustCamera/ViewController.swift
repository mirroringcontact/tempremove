//
//  ViewController.swift
//  JustCamera
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import UIKit
import AVFoundation
import Photos
import AVKit
import Darwin
 
final class ViewController: UIViewController {
 
    @IBOutlet weak var darkView: UIView!
    @IBOutlet weak var videoView: UIView!
    @IBOutlet weak var flipButton: UIButton!
    @IBOutlet weak var recordButton: UIButton!
    @IBOutlet weak var saveVideoIndicatorView: UIActivityIndicatorView!

    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private let videoOutputQueue = DispatchQueue(label: "camera.video.output.queue")
    private let audioOutputQueue = DispatchQueue(label: "camera.audio.output.queue")
    private let writerQueue = DispatchQueue(label: "camera.writer.queue")

    private var captureSession: AVCaptureSession!
    private var previewLayer: AVCaptureVideoPreviewLayer!

    private var videoDataOutput: AVCaptureVideoDataOutput!
    private var audioDataOutput: AVCaptureAudioDataOutput!

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?

    private var currentCameraPosition: AVCaptureDevice.Position = .back
    private var isRecording = false

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var outputURL: URL?

    private var sessionStarted = false
    private var startTime: CMTime = .zero
    private var currentVideoDimensions: CMVideoDimensions?

    override func viewDidLoad() {
        super.viewDidLoad()
        setupCaptureSession()
        prepareWriterToSaveVideoToDiskWithoutDelay()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreviewOrientation()
        previewLayer?.frame = videoView.bounds
    }

    @IBAction func flipClicked(_ sender: Any) {
        flipCamera()
    }

    @IBAction func recordClicked(_ sender: UIButton) {
        if isRecording {
            saveVideoIndicatorView.startAnimating()
            stopRecording(isNeedToSaveToFile: true)
        } else {
            saveVideoIndicatorView.stopAnimating()
            startRecording()
            showAlert("Ok")
        }
    }

    @IBAction func toogleZoomClicked(_ sender: UIButton) {
        guard let device = currentVideoInput?.device else { return }

        do {
            try device.lockForConfiguration()
            if sender.isSelected {
                device.videoZoomFactor = 1.0
            } else {
                let zoom = min(2.0, device.activeFormat.videoMaxZoomFactor)
                device.videoZoomFactor = zoom
            }
            sender.isSelected.toggle()
            device.unlockForConfiguration()
        } catch {
            print("Zoom error: \(error)")
        }
    }
    
    private func prepareWriterToSaveVideoToDiskWithoutDelay() {
        /*
         Когда первый раз запускаешь запись в файл происходит пролагивание и первые пара секунд видео не записываются.Поэтому со старта аплика запускают запись и тут же останавливаю чтобы следующий файл сразу записывался нормально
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
                print("Capture session setup failed: \(error)")
            }

            self.captureSession.commitConfiguration()

            DispatchQueue.main.async {
                self.previewLayer = AVCaptureVideoPreviewLayer(session: self.captureSession)
                self.previewLayer.videoGravity = .resizeAspectFill
                self.previewLayer.frame = self.videoView.bounds
                self.videoView.layer.addSublayer(self.previewLayer)
                self.updatePreviewOrientation()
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
        currentVideoDimensions = nil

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

            guard let writer = self.assetWriter else {
                DispatchQueue.main.async {
                    self.saveVideoIndicatorView.stopAnimating()
                }
                return
            }

            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            writer.finishWriting { [weak self] in
                guard let self, let url = self.outputURL else { return }

                DispatchQueue.main.async {
                    if isNeedToSaveToFile {
                        self.saveVideoToPhotos(url: url) { error in
                            self.saveVideoIndicatorView.stopAnimating()
                            if let error {
                                print("Save error: \(error)")
                            } else {
                                print("Saved to Photos")
                            }
                            
                        }
                    } else {
                        self.darkView.alpha = 0
                        self.saveVideoIndicatorView.stopAnimating()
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

        if #available(iOS 15.0, *) {
            playerVC.modalPresentationStyle = .pageSheet
            if let sheet = playerVC.sheetPresentationController {
                sheet.detents = [.medium()]
                sheet.prefersGrabberVisible = true
            }
        } else {
            playerVC.modalPresentationStyle = .formSheet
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
            currentVideoDimensions = dimensions

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(dimensions.width),
                AVVideoHeightKey: Int(dimensions.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 12_000_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            print(">>> dimensions.width: \(dimensions.width), dimensions.height: \(dimensions.height)")
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true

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
            videoInput = vInput
            audioInput = aInput
        } catch {
            print("Writer setup error: \(error)")
        }
    }

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording else { return }
        if assetWriter == nil {
            setupWriterIfNeeded(with: sampleBuffer)
        }
        
        writerQueue.async { [weak self] in
            guard let self else { return }
            guard let writer = self.assetWriter,
                  let input = self.videoInput else { return }

            if !self.sessionStarted {
                self.startTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                writer.startWriting()
                writer.startSession(atSourceTime: self.startTime)
                self.sessionStarted = true
            }
            guard writer.status == .writing else { return }
            if input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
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

    private func updatePreviewOrientation() {
        guard let connection = previewLayer?.connection else { return }
        
        print(">>> \( UIDevice.current.orientation ), \(AVCaptureDevice.authorizationStatus(for: .video))")
        switch UIDevice.current.orientation {
        case .landscapeLeft:
            connection.videoOrientation = .landscapeRight
        case .landscapeRight:
            connection.videoOrientation = .landscapeRight
        default:
            connection.videoOrientation = .landscapeRight
        }
            
        previewLayer.frame = view.bounds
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
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { _, error in
                DispatchQueue.main.async {
                    completion(error)
                }
            }
        }
    }

    func showAlert(_ text: String) {
        let alert = UIAlertController(
            title: nil,
            message: text,
            preferredStyle: .alert
        )

        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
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
            handleVideo(sampleBuffer)
        } else if output === audioDataOutput {
            handleAudio(sampleBuffer)
        }
    }
}
