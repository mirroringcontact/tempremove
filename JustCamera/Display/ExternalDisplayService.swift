import AVFoundation
import UIKit

/// Drives the external screen (TV). Screens describe what to show through `content`;
/// the TV scene attaches its surface and is redrawn from that model.
@MainActor
final class ExternalDisplayService {
    let frames = CameraFrameSink()

    private(set) var content = ExternalDisplayContent.camera
    private var isLibraryOpen = false
    private var registration: UISceneAccessoryRegistration?
    private weak var surface: CameraDisplayView?
    private var savedOverscan: UIScreen.OverscanCompensation?

    /// Rotation of the live camera picture on the TV, in degrees.
    var cameraRotationDegrees: CGFloat = 0 {
        didSet { surface?.rotationDegrees = cameraRotationDegrees }
    }

    // MARK: Scene

    /// The accessory registration made by the camera screen. Its `isEnabled` follows the model.
    func attach(_ registration: UISceneAccessoryRegistration?) {
        self.registration = registration
        updateRegistration()
    }

    func setLibraryOpen(_ open: Bool) {
        isLibraryOpen = open
        updateRegistration()
    }

    func connect(_ surface: CameraDisplayView) {
        self.surface = surface
        surface.rotationDegrees = cameraRotationDegrees
        frames.setRenderer(surface.displayLayer.sampleBufferRenderer)
        render()
    }

    func disconnect() {
        surface = nil
        savedOverscan = nil
        frames.setRenderer(nil)
    }

    // MARK: Content

    func showCamera() {
        content = .camera
        restoreOverscan()
        frames.setPaused(false)
        updateRegistration()
        render()
    }

    func showPhoto(_ image: UIImage) {
        content = ExternalDisplayContent(media: .photo(image))
        presentLibraryMedia()
    }

    func showVideo(_ player: AVPlayer) {
        content = ExternalDisplayContent(media: .video(player))
        presentLibraryMedia()
    }

    func updateViewport(_ normalized: CGRect) {
        guard content.showsLibraryMedia else { return }
        content.viewport = normalized
        switch content.media {
        case .photo: surface?.setPhotoViewport(normalized)
        case .video: surface?.setVideoViewport(normalized)
        case .camera: break
        }
    }

    func updateVideoRotation(_ quarterTurns: Int) {
        guard case .video = content.media else { return }
        content.quarterTurns = quarterTurns
        surface?.setVideoRotation(quarterTurns)
    }

    // MARK: Rendering

    private func presentLibraryMedia() {
        frames.setPaused(true)
        updateRegistration()
        render()
    }

    private func updateRegistration() {
        registration?.isEnabled = ExternalDisplayContent.sceneEnabled(content: content, isLibraryOpen: isLibraryOpen)
    }

    private func render() {
        guard let surface else { return }
        switch content.media {
        case .camera:
            surface.showCamera()
        case .photo(let image):
            useVisibleTVArea(surface)
            surface.showPhoto(image)
            surface.setPhotoViewport(content.viewport)
        case .video(let player):
            useVisibleTVArea(surface)
            surface.showVideo(player)
            surface.setVideoRotation(content.quarterTurns)
            surface.setVideoViewport(content.viewport)
        }
    }

    /// Visible TV area, so aspect-fit uses the full height and is not clipped by overscan.
    private func useVisibleTVArea(_ surface: CameraDisplayView) {
        guard let screen = surface.window?.screen else { return }
        if savedOverscan == nil {
            savedOverscan = screen.overscanCompensation
        }
        screen.overscanCompensation = .insetBounds
    }

    private func restoreOverscan() {
        guard let savedOverscan else { return }
        surface?.window?.screen.overscanCompensation = savedOverscan
        self.savedOverscan = nil
    }
}
