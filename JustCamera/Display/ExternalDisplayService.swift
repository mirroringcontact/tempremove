import AVFoundation
import UIKit

/// Drives the external screen (TV). Screens describe what to show through `content`;
/// the TV scene attaches its surface and is redrawn from that model.
@MainActor
final class ExternalDisplayService {
    let frames = CameraFrameSink()

    private(set) var content = ExternalDisplayContent.camera
    private var isLibraryOpen = false
    /// While the lock screen is up the TV shows the camera; `content` is kept for after unlock.
    private var isLocked = false
    private var shown: ExternalDisplayContent { isLocked ? .camera : content }
    /// Library video fills the TV instead of sitting in a window over the camera. Kept between videos.
    private(set) var isVideoFullScreen = false
    private var showsCamera: Bool { shown.showsCamera(videoFullScreen: isVideoFullScreen) }
    private var registration: UISceneAccessoryRegistration?
    private weak var surface: CameraDisplayView?
    private var savedOverscan: UIScreen.OverscanCompensation?

    /// Rotation of the live camera picture on the TV, in degrees.
    var cameraRotationDegrees: CGFloat = 0 {
        didSet { surface?.rotationDegrees = cameraRotationDegrees }
    }

    /// Aspect of the phone's preview, so the TV shows the recorded frame only.
    var recordingViewAspect: CGFloat = 16.0 / 9.0 {
        didSet { surface?.recordingViewAspect = recordingViewAspect }
    }

    // MARK: Scene

    /// A TV (HDMI or AirPlay) is attached, whether or not the app's scene is shown on it now.
    var isTVAvailable: Bool { registration?.isAvailable ?? false }

    /// The accessory registration made by the camera screen. Its `isEnabled` follows the model.
    func attach(_ registration: UISceneAccessoryRegistration?) {
        self.registration = registration
        updateRegistration()
    }

    /// Hides library media on the TV while the app is locked and brings it back after unlock.
    func setLocked(_ locked: Bool) {
        guard locked != isLocked else { return }
        isLocked = locked
        if locked { restoreOverscan() }
        frames.setPaused(!showsCamera)
        updateRegistration()
        render()
    }

    func setLibraryOpen(_ open: Bool) {
        isLibraryOpen = open
        updateRegistration()
    }

    func connect(_ surface: CameraDisplayView) {
        self.surface = surface
        surface.rotationDegrees = cameraRotationDegrees
        surface.recordingViewAspect = recordingViewAspect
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

    func setVideoFullScreen(_ fullScreen: Bool) {
        guard fullScreen != isVideoFullScreen else { return }
        isVideoFullScreen = fullScreen
        guard case .video = content.media else { return }
        presentLibraryMedia()
    }

    func updateViewport(_ normalized: CGRect) {
        guard content.showsLibraryMedia else { return }
        content.viewport = normalized
        guard !isLocked else { return }
        switch content.media {
        case .photo: surface?.setPhotoViewport(normalized)
        case .video: surface?.setVideoViewport(normalized)
        case .camera: break
        }
    }

    func updateVideoRotation(_ quarterTurns: Int) {
        guard case .video = content.media else { return }
        content.quarterTurns = quarterTurns
        guard !isLocked else { return }
        surface?.setVideoRotation(quarterTurns)
    }

    // MARK: Rendering

    private func presentLibraryMedia() {
        frames.setPaused(!showsCamera)
        updateRegistration()
        render()
    }

    private func updateRegistration() {
        registration?.isEnabled = isLocked
            || ExternalDisplayContent.sceneEnabled(content: content, isLibraryOpen: isLibraryOpen)
    }

    private func render() {
        guard let surface else { return }
        switch shown.media {
        case .camera:
            surface.showCamera()
        case .photo(let image):
            useVisibleTVArea(surface)
            surface.showPhoto(image)
            surface.setPhotoViewport(content.viewport)
        case .video(let player):
            if isVideoFullScreen {
                useVisibleTVArea(surface)
            } else {
                // The camera stays full screen behind the video window, so the TV keeps its usual overscan.
                restoreOverscan()
            }
            surface.showVideo(player, fullScreen: isVideoFullScreen)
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
