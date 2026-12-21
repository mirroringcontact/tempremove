import AVFoundation
import Testing
import UIKit
@testable import TestCamera

@MainActor
struct ExternalDisplayServiceTests {
    @Test func sceneIsEnabledForCameraOnlyWhileLibraryIsClosed() {
        let photo = ExternalDisplayContent(media: .photo(UIImage()))
        #expect(ExternalDisplayContent.sceneEnabled(content: .camera, isLibraryOpen: false))
        #expect(!ExternalDisplayContent.sceneEnabled(content: .camera, isLibraryOpen: true))
        #expect(ExternalDisplayContent.sceneEnabled(content: photo, isLibraryOpen: true))
    }

    @Test func cameraStaysBehindVideoButNotPhoto() {
        #expect(ExternalDisplayContent.camera.showsCamera)
        #expect(ExternalDisplayContent(media: .video(AVPlayer())).showsCamera)
        #expect(!ExternalDisplayContent(media: .photo(UIImage())).showsCamera)
    }

    @Test func mediaCompareByIdentity() {
        let player = AVPlayer()
        #expect(ExternalDisplayContent.Media.video(player) == .video(player))
        #expect(ExternalDisplayContent.Media.video(player) != .video(AVPlayer()))
        #expect(ExternalDisplayContent.Media.camera != .photo(UIImage()))
    }

    @Test func showingMediaResetsViewportAndCameraIgnoresUpdates() {
        let display = ExternalDisplayService()
        display.updateViewport(CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(display.content == .camera)

        let player = AVPlayer()
        display.showVideo(player)
        display.updateViewport(CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        display.updateVideoRotation(3)
        #expect(display.content.viewport == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        #expect(display.content.quarterTurns == 3)

        let image = UIImage()
        display.showPhoto(image)
        #expect(display.content == ExternalDisplayContent(media: .photo(image)))
        display.updateVideoRotation(1)
        #expect(display.content.quarterTurns == 0)

        display.showCamera()
        #expect(display.content == .camera)
    }
}
