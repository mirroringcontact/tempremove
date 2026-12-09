import AVFoundation
import AVKit
import UIKit

/// Opening files from the grid in the photo viewer or the video player.
extension VideoLibraryViewController {
    func presentPhoto(_ url: URL) {
        playbackURL = url
        let controller = makePhotoViewer(url: url)
        showAppOverlay(controller)
        attachPaging(to: controller.view)
    }

    func presentVideo(_ video: SavedMedia) {
        guard loopingPlayer == nil,
              let camera = appCoordinator else { return }
        playbackCoordinator = camera
        playbackURL = video.url
        let (controller, player) = makeVideoViewer(url: video.url)
        camera.beginLibraryPlayback { [weak self, controller, player] error in
            guard let self, self.loopingPlayer === player else { return }
            if let error {
                stopVideoPlayback()
                showResult(error.localizedDescription)
                return
            }
            guard viewIfLoaded?.window != nil else {
                stopVideoPlayback()
                return
            }
            if !camera.showLibraryVideo(controller, onClose: { [weak self] in self?.stopVideoPlayback() }) {
                stopVideoPlayback()
                return
            }
            self.attachPaging(to: controller.view)
        }
    }

    func makePhotoViewer(url: URL) -> PhotoViewController {
        let controller = PhotoViewController(url: url)
        controller.media = media
        controller.edits = edits
        controller.display = display
        photoViewer = controller
        return controller
    }

    /// A player view for `url` with a new looping player, which becomes `loopingPlayer`.
    func makeVideoViewer(url: URL) -> (LibraryPlayerViewController, AVPlayer) {
        let controller = LibraryPlayerViewController()
        controller.media = media
        controller.edits = edits
        controller.display = display
        videoViewer = controller
        let player = AVPlayer(url: url)
        player.allowsExternalPlayback = true
        // The TV scene draws this player itself. External playback would replace that scene.
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.externalPlaybackVideoGravity = .resizeAspect
        player.actionAtItemEnd = .none
        loopingPlayer = player
        observeLoopEnd(of: player)
        controller.player = player
        controller.videoGravity = .resizeAspect
        return (controller, player)
    }

    /// Restarts `player` from the beginning whenever its current item ends.
    func observeLoopEnd(of player: AVPlayer) {
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
            self.playbackEndObserver = nil
        }
        playbackEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [weak self, weak player] _ in
            guard let self, let player, self.loopingPlayer === player else { return }
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
                DispatchQueue.main.async {
                    guard finished, let self, let player, self.loopingPlayer === player else { return }
                    player.play()
                }
            }
        }
    }

    /// An edit replaced these originals. Whatever shows one of them reloads from the new file,
    /// and its grid cell reloads with the next list.
    func handleReplacedFiles(_ replaced: [URL: URL]) {
        pendingRefresh.formUnion(replaced.values)
        guard let current = playbackURL, let updated = replaced[current] else { return }
        playbackURL = updated
        if let viewer = photoViewer, viewer.displayedURL == current {
            viewer.reloadImage(from: updated)
        }
        if let player = loopingPlayer, videoViewer != nil {
            player.replaceCurrentItem(with: AVPlayerItem(url: updated))
            observeLoopEnd(of: player)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        stopVideoPlayback()
    }

    func stopVideoPlayback() {
        loopingPlayer?.pause()
        loopingPlayer = nil
        videoViewer = nil
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
            self.playbackEndObserver = nil
        }
        playbackCoordinator?.endLibraryPlayback()
        playbackCoordinator = nil
        guard !keepPlaybackURL else { return }
        playbackURL = nil
        isPaging = false
    }

    /// Called when the app locks: the library is about to be removed, so nothing it started may keep running.
    func cancelPendingWork() {
        loadingTask?.cancel()
        actionTask?.cancel()
        importTask?.cancel()
        changesTask?.cancel()
        if presentedViewController is ImportPhotoPickerHost {
            (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(false)
        }
        stopVideoPlayback()
    }
}
