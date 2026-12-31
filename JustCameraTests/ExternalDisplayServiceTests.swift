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

    @Test func cameraStaysBehindWindowedVideoOnly() {
        let video = ExternalDisplayContent(media: .video(AVPlayer()))
        #expect(ExternalDisplayContent.camera.showsCamera(videoFullScreen: true))
        #expect(video.showsCamera(videoFullScreen: false))
        #expect(!video.showsCamera(videoFullScreen: true))
        #expect(!ExternalDisplayContent(media: .photo(UIImage())).showsCamera(videoFullScreen: false))
    }

    @Test func videoLayoutIsKeptBetweenVideos() {
        let display = ExternalDisplayService()
        #expect(display.videoLayout == .mini)
        display.cycleVideoLayout()
        #expect(display.videoLayout == .half)
        display.cycleVideoLayout()
        #expect(display.videoLayout == .full)
        display.cycleVideoLayout()
        #expect(display.videoLayout == .mini)
        display.cycleVideoLayout()
        display.cycleVideoLayout()
        display.showVideo(AVPlayer())
        display.showCamera()
        display.showVideo(AVPlayer())
        #expect(display.videoLayout == .full)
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
