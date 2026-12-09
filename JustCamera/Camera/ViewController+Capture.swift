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

    /*
     Первая запись в процессе лагала: первые секунды видео были одним застывшим кадром.
     Причина в разовой инициализации при первом использовании: Core Image компилирует
     Metal-шейдеры для поворота/масштаба кадра, VideoToolbox поднимает H.264-кодер 4K.
     Пока это идёт, рендер кадра и isReadyForMoreMediaData тормозят, AVCaptureVideoDataOutput
     выбрасывает опоздавшие кадры (alwaysDiscardsLateVideoFrames), и в файле остаётся дыра.
     Раньше это лечилось видимой 2-секундной записью при старте. Теперь тот же путь
     (тот же CIContext, те же настройки writer) один раз прогоняется в фоне во временный
     файл на первом кадре камеры: без затемнения и без блокировки кнопки записи.
     */
    func prewarmRecordingPipeline(with sampleBuffer: CMSampleBuffer, previewAspect: CGFloat, rotationRadians: CGFloat) {
        prewarmQueue.async { [self] in
            guard let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("prewarm-" + UUID().uuidString + ".mp4")
            guard let made = makeRecordingWriter(url: url, videoBuffer: sampleBuffer,
                                                 previewAspect: previewAspect, rotationRadians: rotationRadians) else { return }
            let started = Date()
            made.writer.startWriting()
            made.writer.startSession(atSourceTime: .zero)
            made.audioInput.markAsFinished()
            for index in 0..<10 {
                guard made.writer.status == .writing,
                      let pool = made.adaptor.pixelBufferPool else { break }
                var destination: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
                      let destination else { break }
                renderRecordingFrame(source, into: destination, rotationRadians: rotationRadians)
                let deadline = Date().addingTimeInterval(3)
                while !made.videoInput.isReadyForMoreMediaData && Date() < deadline {
                    usleep(10_000)
                }
                guard made.videoInput.isReadyForMoreMediaData else { break }
                _ = made.adaptor.append(destination, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30))
            }
            made.videoInput.markAsFinished()
            made.writer.finishWriting {
                try? FileManager.default.removeItem(at: url)
                #if DEBUG
                print("Recording prewarm took \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
                #endif
            }
        }
    }

    func renderRecordingFrame(_ source: CVPixelBuffer, into destination: CVPixelBuffer, rotationRadians radians: CGFloat) {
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

    /// Starts a recording owned by the current profile. Refuses while the app is locked.
    @discardableResult
    func startRecording() -> Bool {
        guard let profile = access.currentProfile else { return false }
        do {
            let url = try environment.media.recordingURL(for: profile)
            // async: the main thread must not wait for writerQueue. The queue is FIFO,
            // so a later writerQueue.sync read on main still sees isRecording == true.
            writerQueue.async { [self] in
                outputURL = url
                recordingProfile = profile
                assetWriter = nil
                videoInput = nil
                audioInput = nil
                sessionStarted = false
                startTime = .zero
                recordingAdaptor = nil
                isRecording = true
            }
            return true
        } catch {
            darkView.alpha = 0
            presentRecordingError(error)
            return false
        }
    }

    func stopRecording(isNeedToSaveToFile: Bool) {
        let media = environment.media
        writerQueue.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.isRecording = false
            guard let url = self.outputURL, let profile = self.recordingProfile else { return }
            let writer = self.assetWriter
            self.outputURL = nil
            self.recordingProfile = nil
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
                        try media.saveRecording(url, to: profile)
                    } else {
                        try FileManager.default.removeItem(at: url)
                    }
                    DispatchQueue.main.async {
                        if isNeedToSaveToFile {
                            self.showAlert("no")
                        } else {
                            self.darkView.alpha = 0
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.darkView.alpha = 0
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

    struct RecordingWriter {
        let writer: AVAssetWriter
        let videoInput: AVAssetWriterInput
        let audioInput: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }

    /// Builds the writer for the first frame. Runs on videoOutputQueue, outside writerQueue,
    /// because creating AVAssetWriter and starting the encoder can take tens of milliseconds.
    func makeRecordingWriter(url: URL, videoBuffer: CMSampleBuffer,
                             previewAspect: CGFloat, rotationRadians: CGFloat) -> RecordingWriter? {
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

            let format = CMSampleBufferGetFormatDescription(videoBuffer)!
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            let size = RecordingFrameSize(sourceWidth: dimensions.width, sourceHeight: dimensions.height,
                                          rotationRadians: rotationRadians, previewAspect: previewAspect)
            let width = size.width
            let height = size.height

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

            return RecordingWriter(writer: writer, videoInput: vInput, audioInput: aInput, adaptor: adaptor)
        } catch {
            print("Writer setup error: \(error)")
            return nil
        }
    }

    /// Runs on videoOutputQueue. writerQueue is held only for short reads and the final append:
    /// writer creation and the Core Image render happen outside it, so the main thread
    /// (toggleRecording, qualityClicked) never waits for a 4K frame.
    func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        let radians = -recordingRotation * .pi / 180 // Core Image uses a bottom-left origin.
        let previewAspect = recordingPixelAspect
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        let snapshot: (url: URL, current: RecordingWriter?)? = writerQueue.sync {
            guard isRecording, let outputURL else { return nil }
            guard let writer = assetWriter, let vInput = videoInput,
                  let aInput = audioInput, let adaptor = recordingAdaptor else { return (outputURL, nil) }
            return (outputURL, RecordingWriter(writer: writer, videoInput: vInput, audioInput: aInput, adaptor: adaptor))
        }
        guard let snapshot else { return }

        let recording: RecordingWriter
        if let current = snapshot.current {
            recording = current
        } else {
            guard let made = makeRecordingWriter(url: snapshot.url, videoBuffer: sampleBuffer,
                                                 previewAspect: previewAspect, rotationRadians: radians) else { return }
            made.writer.startWriting()
            made.writer.startSession(atSourceTime: presentationTime)
            let installed: Bool = writerQueue.sync {
                // Recording may have been stopped (or restarted) while the writer was being built.
                guard isRecording, outputURL == snapshot.url, assetWriter == nil else { return false }
                assetWriter = made.writer
                videoInput = made.videoInput
                audioInput = made.audioInput
                recordingAdaptor = made.adaptor
                startTime = presentationTime
                sessionStarted = true
                return true
            }
            guard installed else {
                made.writer.cancelWriting()
                try? FileManager.default.removeItem(at: snapshot.url)
                return
            }
            recording = made
        }

        let writer = recording.writer
        guard writer.status == .writing,
              recording.videoInput.isReadyForMoreMediaData,
              let source = CMSampleBufferGetImageBuffer(sampleBuffer),
              let pool = recording.adaptor.pixelBufferPool else { return }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
              let destination else { return }
        renderRecordingFrame(source, into: destination, rotationRadians: radians)

        // Append under writerQueue: stopRecording calls markAsFinished there after clearing
        // isRecording, and appending after markAsFinished raises an exception.
        writerQueue.sync {
            guard isRecording, assetWriter === writer, writer.status == .writing,
                  recording.videoInput.isReadyForMoreMediaData else { return }
            if !recording.adaptor.append(destination, withPresentationTime: presentationTime) {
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
            if !didStartPrewarm {
                didStartPrewarm = true
                prewarmRecordingPipeline(with: sampleBuffer,
                                         previewAspect: recordingPixelAspect,
                                         rotationRadians: -recordingRotation * .pi / 180)
            }
            if !tvShowsLibraryMedia, let renderer = tvRenderer {
                if renderer.requiresFlushToResumeDecoding { renderer.flush() }
                if renderer.isReadyForMoreMediaData { renderer.enqueue(sampleBuffer) }
            }
            handleVideo(sampleBuffer)
        } else if output === audioDataOutput {
            handleAudio(sampleBuffer)
        }
    }

    #if DEBUG
    func captureOutput(_ output: AVCaptureOutput,
                       didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === videoDataOutput, writerQueue.sync(execute: { isRecording }) else { return }
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        print("Recording dropped video frame: \(String(describing: reason))")
    }
    #endif
}
