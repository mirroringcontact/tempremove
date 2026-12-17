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
        if let output = capture.videoOutput.connection(with: .video) {
            let remainingRotation = captureRotation - output.videoRotationAngle
            let degrees = output.isVideoMirrored ? -remainingRotation : remainingRotation
            display.cameraRotationDegrees = degrees
            recorder.setRotation(degrees: degrees)
            skinSmoother.setRotation(degrees: degrees)
            layoutSkinFilterLayer()
            updateRecordingDim()
        }
    }

}
