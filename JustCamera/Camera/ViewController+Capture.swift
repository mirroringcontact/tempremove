import AVFoundation
import AVKit
import CoreImage
import Darwin
import UIKit

extension ViewController {

    func setupAudioSession() {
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

    func setupRemoteControlEvents() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    func observeAudioRouteChanges() {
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
    func audioRouteChanged() {
        sessionQueue.async { [weak self] in
            guard let self, !self.isLibraryPlaybackActive else { return }
            self.useBluetoothInputIfAvailable()
        }
    }

    func useBluetoothInputIfAvailable() {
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

    func isAirPodsPort(_ port: AVAudioSessionPortDescription) -> Bool {
        port.portName.localizedCaseInsensitiveContains("AirPods") ||
        port.portType == .bluetoothA2DP ||
        port.portType == .bluetoothHFP ||
        port.portType == .bluetoothLE
    }

    func prepareWriterToSaveVideoToDiskWithoutDelay() {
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

    func setupCaptureSession() {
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

            let appliedQuality = self.setCapturePreset(for: .uhd4K)
            self.captureSession.commitConfiguration()

            DispatchQueue.main.async {
                self.captureQuality = appliedQuality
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

    func applyCaptureQuality(_ requested: CaptureQuality, changeID: Int) {
        captureSession.beginConfiguration()
        let applied = setCapturePreset(for: requested)
        captureSession.commitConfiguration()
        DispatchQueue.main.async { [weak self] in
            guard let self, changeID == qualityChangeID else { return }
            let corrected = captureQuality != applied
            captureQuality = applied
            if corrected {
                showQualityTitleBriefly()
            }
        }
    }

    func setCapturePreset(for quality: CaptureQuality) -> CaptureQuality {
        let preset = quality.preset(supports4K: captureSession.canSetSessionPreset(.hd4K3840x2160))
        if captureSession.canSetSessionPreset(preset) {
            captureSession.sessionPreset = preset
        }
        return captureSession.sessionPreset == .hd4K3840x2160 ? .uhd4K : .hd1920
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

    @objc func resumeCaptureSession() {
        sessionQueue.async { [weak self] in
            guard let self, !self.isLibraryPlaybackActive, self.currentVideoInput != nil,
                  !self.captureSession.isRunning,
                  !self.captureSession.isInterrupted else { return }
            self.captureSession.startRunning()
        }
    }

    @objc func captureSessionFailed(_ notification: Notification) {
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

    @objc func captureSessionInterrupted(_ notification: Notification) {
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

    func configureVideoInput(position: AVCaptureDevice.Position) throws {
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

    func configureAudioInput() throws {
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

    func configureVideoOutput() {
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

    func configureAudioOutput() {
        audioDataOutput = AVCaptureAudioDataOutput()
        audioDataOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)

        guard captureSession.canAddOutput(audioDataOutput) else {
            print("Cannot add audio output")
            return
        }

        captureSession.addOutput(audioDataOutput)
    }

    func camera(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        ).devices

        return devices.first { $0.position == position }
    }

    @objc
    func flipCamera() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            self.captureSession.beginConfiguration()

            let newPosition: AVCaptureDevice.Position = self.currentCameraPosition == .back ? .front : .back

            do {
                try self.configureVideoInput(position: newPosition)
                self.currentCameraPosition = newPosition

                if let connection = self.videoDataOutput?.connection(with: .video),
                   connection.isVideoMirroringSupported {
                    connection.videoOrientation = self.lastLandscapeOrientation
                    connection.isVideoMirrored = (newPosition == .front)
                }
            } catch {
                print("Flip camera error: \(error)")
            }

            if !self.writerQueue.sync(execute: { self.isRecording }) {
                _ = self.setCapturePreset(for: self.captureQuality)
            }
            self.captureSession.commitConfiguration()
            let applied: CaptureQuality = self.captureSession.sessionPreset == .hd4K3840x2160 ? .uhd4K : .hd1920

            DispatchQueue.main.async {
                self.captureQuality = applied
                self.updatePreviewOrientation()
            }
        }
    }

    func startRecording() {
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

    func stopRecording(isNeedToSaveToFile: Bool) {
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

    func presentRecordingError(_ error: Error) {
        let alert = AppAlertController(title: "Ошибка записи", message: error.localizedDescription)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        showOverlay(alert)
    }

    func setupWriterIfNeeded(with videoBuffer: CMSampleBuffer, previewAspect: CGFloat, rotationRadians: CGFloat) {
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

    func handleVideo(_ sampleBuffer: CMSampleBuffer) {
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

    func handleAudio(_ sampleBuffer: CMSampleBuffer) {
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
