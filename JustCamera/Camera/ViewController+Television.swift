import AVFoundation
import AVKit
import UIKit

extension ViewController {

    var display: ExternalDisplayService { environment.display }

    func registerTVPreview() {
        let config = UISceneConfiguration()
        config.delegateClass = CameraDisplayDelegate.self
        display.setLibraryOpen(coordinator?.isLibraryOpen ?? false)
        display.attach(registerSceneAccessory(.externalNonInteractive(sceneConfiguration: config)))
    }

    func updatePreviewOrientation() {
        guard let connection = previewLayer?.connection,
              let cameraInput = connection.inputPorts.first(where: { $0.mediaType == .video })?.input as? AVCaptureDeviceInput else { return }

        if previewRotationCoordinator?.device !== cameraInput.device {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: cameraInput.device, previewLayer: previewLayer)
            // On launch, until the sensors say otherwise, the phone is taken to be held the way the screen is turned.
            if previewRotationCoordinator == nil {
                switch view.window?.windowScene?.effectiveGeometry.interfaceOrientation {
                case .landscapeLeft: lastLandscapeOrientation = .landscapeLeft
                case .landscapeRight: lastLandscapeOrientation = .landscapeRight
                default: break
                }
            }
            previewRotationCoordinator = coordinator
            lastLandscapePreviewAngle = coordinator.videoRotationAngleRelative(toDeviceOrientation: lastLandscapeOrientation)
            previewRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updatePreviewOrientation() }
            }
            tvRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updatePreviewOrientation() }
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
        updateCameraFlip()
        // A flipped screen turns the preview with it, so the picture itself keeps the interface's turn.
        let previewAngle = ((lastLandscapePreviewAngle + (cameraFlipped ? 180 : 0)).truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        if connection.videoRotationAngle != previewAngle,
           connection.isVideoRotationAngleSupported(previewAngle) {
            connection.videoRotationAngle = previewAngle
        }
        let captureRotation = lastLandscapeOrientation == .landscapeRight
            ? landscapeRightAngle : landscapeLeftAngle
        if let output = capture.videoOutput.connection(with: .video) {
            func turn(to angle: CGFloat) -> CGFloat {
                let remaining = angle - output.videoRotationAngle
                return output.isVideoMirrored ? -remaining : remaining
            }
            let degrees = turn(to: captureRotation)
            recordingRotationDegrees = degrees
            isPhoneUpright = abs(Int(((captureAngle - captureRotation) / 90).rounded())) % 2 == 1
            // The TV keeps the world level however the phone is held, portrait included. Upright, the file
            // is the same level 16:9 band as the TV.
            let levelDegrees = turn(to: (captureAngle / 90).rounded() * 90)
            display.cameraRotationDegrees = levelDegrees
            recorder.setRotation(degrees: isPhoneUpright ? levelDegrees : degrees, levelBand: isPhoneUpright)
            skinSmoother.setRotation(degrees: degrees)
            layoutSkinFilterLayer()
            updateRecordingDim()
        }
    }

}
