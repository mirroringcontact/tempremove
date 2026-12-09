import AVFoundation
import AVKit
import CoreImage
import Darwin
import UIKit

extension ViewController {

    func registerTVPreview() {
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

    func presentLibraryMediaOnTV() {
        videoOutputQueue.sync { self.tvShowsLibraryMedia = true }
        displayRegistration?.isEnabled = true
        applyLibraryMediaOnTV()
    }

    func applyLibraryMediaOnTV() {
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

    func restoreTVOverscan() {
        guard let savedOverscan else { return }
        tvSurface?.window?.screen.overscanCompensation = savedOverscan
        self.savedOverscan = nil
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
            tvSurface?.rotationDegrees = degrees
            videoOutputQueue.async { self.recordingRotation = degrees }
        }
    }

}
