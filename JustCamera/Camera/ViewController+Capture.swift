import AVFoundation
import AVKit
import Capture
import CoreImage
import Logging
import UIKit

extension ViewController {

    func setupRemoteControlEvents() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    nonisolated var capture: CaptureEngine { environment.capture }

    /// Hands the sample outputs to this controller and starts the camera. Results arrive in `captureStates`.
    func setupCaptureSession() {
        capture.isRecording = { [recorder] in recorder.isRecording }
        // The recording cannot go on: stop now, so the user sees it at once and keeps what was written.
        recorder.onWriterFailure = { [weak self] _ in
            guard let self, recorder.isRecording else { return }
            stopRecording()
        }
        frameSink = display.frames
        let states = capture.states
        captureStateTask = Task { [weak self] in
            for await state in states {
                self?.handleCaptureState(state)
            }
        }
        capture.start(videoDelegate: self, videoQueue: videoOutputQueue,
                      audioDelegate: self, audioQueue: audioOutputQueue)
    }

    func handleCaptureState(_ state: CaptureState) {
        switch state {
        case .idle, .running:
            break
        case .configured(let quality):
            captureQuality = quality
            installPreviewLayer(visible: !isAppLocked)
            registerTVPreview()
        case .failed(let message):
            presentRecordingError(NSError(domain: "Camera", code: -3, userInfo: [NSLocalizedDescriptionKey: message]))
        case .interrupted(let reason, let inBackground):
            // Background interruptions end automatically when the app becomes active.
            guard !inBackground, viewIfLoaded?.window != nil, coordinator?.isCameraFrontmost ?? true else { return }
            presentRecordingError(NSError(domain: "Camera", code: reason,
                userInfo: [NSLocalizedDescriptionKey: CaptureState.interruptionMessage(reason: reason)]))
        case .permissionDenied(let camera, let microphone):
            presentPermissionAlert(CaptureState.permissionMessage(camera: camera, microphone: microphone))
        }
    }

    func presentPermissionAlert(_ message: String) {
        let alert = AppAlertController(title: "Нужен доступ", message: message)
        alert.addAction(AppAlertAction(title: "Открыть Настройки", style: .default) { _ in
            ButtonHaptics.shared.play()
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(AppAlertAction(title: "OK", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        coordinator?.showOverlay(alert)
    }

    func beginLibraryPlayback(completion: @escaping (Error?) -> Void) {
        // With a TV attached the camera keeps running: it stays behind the video there.
        capture.suspendForPlayback(keepCamera: display.isTVAvailable) { completion($0) }
    }

    func endLibraryPlayback() {
        capture.resumeAfterPlayback()
    }

    func resumeCaptureSession() {
        capture.resume()
    }

    /// Builds the preview layer so rotation and the TV can follow the camera.
    /// While the app is locked the layer stays out of the window: launch must not show a live frame.
    func installPreviewLayer(visible: Bool) {
        if previewLayer == nil {
            let layer = AVCaptureVideoPreviewLayer(session: capture.session)
            layer.backgroundColor = UIColor.black.cgColor
            layer.videoGravity = .resizeAspectFill
            previewLayer = layer
        }
        updatePreviewOrientation()
        guard visible, previewLayer.superlayer == nil else { return }
        layoutCameraPreview()
        videoView.layer.addSublayer(previewLayer)
        videoView.layer.addSublayer(skinFilterLayer)
        videoView.layer.addSublayer(recordingDim)
    }

    func revealCameraPreview() {
        guard !isAppLocked else { return }
        installPreviewLayer(visible: true)
    }

    func flipCamera() {
        capture.switchCamera(outputOrientation: lastLandscapeOrientation) { [weak self] applied, error in
            guard let self else { return }
            if let error { Logger.log("Flip camera error: \(error)") }
            captureQuality = applied
            updatePreviewOrientation()
        }
    }

    nonisolated var recorder: RecordingPipeline { environment.recorder }

    /// Starts a recording owned by the current profile. Refuses while the app is locked.
    @discardableResult
    func startRecording() -> Bool {
        guard let profile = access.currentProfile else { return false }
        do {
            _ = try recorder.start(profile: profile)
            return true
        } catch {
            presentRecordingError(error)
            return false
        }
    }

    /// Saves to the profile the recording started in, even if the app locked meanwhile.
    func stopRecording() {
        // Завершение mp4 (finishWriting и перенос в медиатеку) должно успеть и в фоне:
        // без background task процесс могут приостановить, и файл останется без moov.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FinishRecording") {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        recorder.stop { [weak self] result in
            defer {
                if backgroundTask != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                    backgroundTask = .invalid
                }
            }
            guard let self else { return }
            switch result {
            case .success(.saved):
                showAlert("no")
            case .success(.savedUntilFailure(let details)):
                showAlert("no")
                presentRecordingError(NSError(domain: "Recording", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Запись прервалась, сохранено до момента ошибки.\n\(details)"
                ]))
            case .failure(let error):
                presentRecordingError(error)
            }
        }
    }


    func presentRecordingError(_ error: Error) {
        let alert = AppAlertController(title: "Ошибка записи", message: error.localizedDescription)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        coordinator?.showOverlay(alert)
    }

}

extension ViewController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }

        if output === capture.videoOutput {
            let magnifier = skinSmoother
            let frame = magnifier.process(sampleBuffer)
            if magnifier.isEnabled { magnifier.previewFrames.enqueue(frame) }
            frameSink.enqueue(frame)
            recorder.appendVideo(frame)
        } else if output === capture.audioOutput {
            recorder.appendAudio(sampleBuffer)
        }
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput,
                       didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === capture.videoOutput, recorder.isRecording else { return }
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        Logger.log("Recording dropped video frame: \(String(describing: reason))")
    }
}
