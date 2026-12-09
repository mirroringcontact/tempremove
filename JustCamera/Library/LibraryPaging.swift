import AVFoundation
import AVKit
import Photos
import PhotosUI
import UIKit

extension VideoLibraryViewController {

    func attachPaging(to view: UIView) {
        if let pagePan { pagePan.view?.removeGestureRecognizer(pagePan) }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(page(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        pagePan = pan
    }

    func isReadyToPage(_ host: UIView) -> Bool {
        if host === videoViewer?.view { return videoViewer?.isReadyToPage ?? false }
        if host === photoViewer?.view { return photoViewer?.isReadyToPage ?? false }
        return false
    }

    func canStep(_ delta: Int) -> Bool {
        guard let playbackIndex else { return false }
        return videos.indices.contains(playbackIndex + delta)
    }

    @objc func page(_ gesture: UIPanGestureRecognizer) {
        guard let host = gesture.view, let container = host.superview else { return }
        let translation = gesture.translation(in: container).x
        switch gesture.state {
        case .changed:
            var offset = translation
            if offset < 0, !canStep(1) { offset *= 0.3 }
            if offset > 0, !canStep(-1) { offset *= 0.3 }
            host.transform = CGAffineTransform(translationX: offset, y: 0)
            updatePagePreview(host: host, offset: offset)
        case .cancelled, .failed:
            snapBackPage(host: host)
        case .ended:
            let velocity = gesture.velocity(in: container).x
            let projected = translation + velocity * 0.12
            let threshold = max(80, host.bounds.width * 0.22)
            let delta: Int
            if projected <= -threshold, canStep(1) { delta = 1 }
            else if projected >= threshold, canStep(-1) { delta = -1 }
            else { delta = 0 }
            guard delta != 0 else {
                snapBackPage(host: host)
                return
            }
            commitPage(delta: delta, host: host)
        default:
            break
        }
    }

    /// The next page travels next to the current one while dragging, like in Photos.
    func updatePagePreview(host: UIView, offset: CGFloat) {
        ensurePageBackdrop(host: host)
        guard offset != 0 else {
            removePagePreview()
            return
        }
        let delta = offset < 0 ? 1 : -1
        guard canStep(delta) else {
            pagePreviewTimeout?.cancel()
            pagePreviewTimeout = nil
            pagePreviewObservation = nil
            pagePreview?.removeFromSuperview()
            pagePreview = nil
            pagePreviewDelta = 0
            return
        }
        if pagePreview == nil || pagePreviewDelta != delta {
            createPagePreview(delta: delta, host: host)
        }
        let width = host.bounds.width
        pagePreview?.transform = CGAffineTransform(translationX: offset + (delta > 0 ? width : -width), y: 0)
    }

    func ensurePageBackdrop(host: UIView) {
        guard pageBackdrop == nil, let container = host.superview else { return }
        let backdrop = UIView()
        backdrop.backgroundColor = .black
        backdrop.bounds = host.bounds
        backdrop.center = host.center
        container.insertSubview(backdrop, belowSubview: host)
        pageBackdrop = backdrop
    }

    func createPagePreview(delta: Int, host: UIView) {
        pagePreviewTimeout?.cancel()
        pagePreviewTimeout = nil
        pagePreviewObservation = nil
        pagePreview?.removeFromSuperview()
        pagePreview = nil
        guard let container = host.superview, let playbackIndex,
              videos.indices.contains(playbackIndex + delta) else { return }
        let item = videos[playbackIndex + delta]
        let preview = UIImageView()
        preview.backgroundColor = .black
        preview.contentMode = .scaleAspectFit
        preview.bounds = host.bounds
        preview.center = host.center
        container.insertSubview(preview, belowSubview: host)
        pagePreview = preview
        pagePreviewDelta = delta
        if item.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: item.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 900, height: 900)
            Task { [weak preview] in
                guard let frame = try? await generator.image(at: .zero).image else { return }
                let image = UIImage(cgImage: frame)
                DispatchQueue.main.async { preview?.image = image }
            }
        } else {
            Task { [weak preview] in
                let image = await Task.detached { MediaImage.load(item.url, maximumDimension: 2048) }.value
                guard let image else { return }
                DispatchQueue.main.async { preview?.image = image }
            }
        }
    }

    func snapBackPage(host: UIView) {
        let width = host.bounds.width
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
            host.transform = .identity
            if let preview = self.pagePreview {
                preview.transform = CGAffineTransform(translationX: self.pagePreviewDelta > 0 ? width : -width, y: 0)
            }
        } completion: { _ in
            self.removePagePreview()
        }
    }

    func removePagePreview() {
        pagePreviewTimeout?.cancel()
        pagePreviewTimeout = nil
        pagePreviewObservation = nil
        pagePreview?.removeFromSuperview()
        pagePreview = nil
        pagePreviewDelta = 0
        pageBackdrop?.removeFromSuperview()
        pageBackdrop = nil
    }

    /// Keep the still of the next video on screen until its first real frame shows, so the page does not flash black.
    func keepPagePreviewUntilReady(isVideo: Bool) {
        guard isVideo, let preview = pagePreview, let viewer = videoViewer else {
            removePagePreview()
            return
        }
        preview.superview?.bringSubviewToFront(preview)
        let timeout = DispatchWorkItem { [weak self] in self?.removePagePreview() }
        pagePreviewTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: timeout)
        pagePreviewObservation = viewer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] controller, _ in
            guard controller.isReadyForDisplay else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.removePagePreview() }
        }
    }

    func commitPage(delta: Int, host: UIView) {
        isPaging = true
        pageLoadID += 1
        let load = pageLoadID
        ButtonHaptics.shared.play()
        resolveNeighbor(delta: delta) { [weak self] url, isVideo, index in
            guard let self, self.pageLoadID == load else { return }
            guard let url else {
                self.snapBackPage(host: host)
                self.isPaging = false
                return
            }
            // A fast flick can commit before the drag created the neighbour still.
            if self.pagePreview == nil || self.pagePreviewDelta != delta {
                self.createPagePreview(delta: delta, host: host)
            }
            let width = host.bounds.width
            self.pagePreview?.transform = CGAffineTransform(
                translationX: host.transform.tx + (delta > 0 ? width : -width), y: 0)
            let exitX: CGFloat = delta > 0 ? -width : width
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
                host.transform = CGAffineTransform(translationX: exitX, y: 0)
                self.pagePreview?.transform = .identity
            } completion: { _ in
                let sameViewer = (isVideo && host === self.videoViewer?.view)
                    || (!isVideo && host === self.photoViewer?.view)
                if sameViewer {
                    self.showPagedItem(url, isVideo: isVideo, index: index, host: host)
                    host.transform = .identity
                } else {
                    self.presentPagedViewer(url, isVideo: isVideo, index: index, enterX: 0)
                }
                self.keepPagePreviewUntilReady(isVideo: isVideo)
                self.isPaging = false
            }
        }
    }

    func resolveNeighbor(delta: Int, completion: @escaping (URL?, Bool, Int) -> Void) {
        guard let playbackIndex, canStep(delta) else {
            completion(nil, false, 0)
            return
        }
        let next = playbackIndex + delta
        let item = videos[next]
        finishResolvingVideo(item.url, isVideo: item.isVideo, index: next, completion: completion)
    }

    func finishResolvingVideo(_ url: URL, isVideo: Bool, index: Int, completion: @escaping (URL?, Bool, Int) -> Void) {
        guard isVideo, loopingPlayer == nil else {
            completion(url, isVideo, index)
            return
        }
        guard let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController else {
            completion(nil, true, index)
            return
        }
        playbackCamera = camera
        camera.beginLibraryPlayback { [weak self] error in
            guard let self else { return }
            if error != nil {
                if self.loopingPlayer == nil { self.playbackCamera = nil }
                completion(nil, true, index)
                return
            }
            completion(url, true, index)
        }
    }

    func showPagedItem(_ url: URL, isVideo: Bool, index: Int, host: UIView) {
        playbackIndex = index
        if isVideo {
            let item = AVPlayerItem(url: url)
            loopingPlayer?.replaceCurrentItem(with: item)
            if let observer = playbackEndObserver {
                NotificationCenter.default.removeObserver(observer)
                playbackEndObserver = nil
            }
            if let player = loopingPlayer {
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
                display.showVideo(player)
            }
            videoViewer?.showPagedVideo()
        } else if let image = MediaImage.load(url, maximumDimension: 4096) {
            photoViewer?.showPagedImage(image, url: url)
        }
    }

    func presentPagedViewer(_ url: URL, isVideo: Bool, index: Int, enterX: CGFloat) {
        playbackIndex = index
        keepPlaybackIndex = true
        if isVideo {
            photoViewer?.closeAppOverlay(animated: false)
            photoViewer = nil
            guard let camera = playbackCamera ?? (UIApplication.shared.delegate as? AppDelegate)?.cameraController else {
                keepPlaybackIndex = false
                return
            }
            playbackCamera = camera
            let controller = LibraryPlayerViewController()
            controller.media = media
            controller.display = display
            videoViewer = controller
            let player = AVPlayer(url: url)
            player.allowsExternalPlayback = true
            player.usesExternalPlaybackWhileExternalScreenIsActive = false
            player.externalPlaybackVideoGravity = .resizeAspect
            player.actionAtItemEnd = .none
            loopingPlayer = player
            if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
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
            controller.player = player
            controller.videoGravity = .resizeAspect
            if !camera.showLibraryVideo(controller, onClose: { [weak self] in self?.stopVideoPlayback() },
                                        animated: false, coveringOverlays: true) {
                stopVideoPlayback()
                keepPlaybackIndex = false
                return
            }
            controller.view.transform = CGAffineTransform(translationX: enterX, y: 0)
            attachPaging(to: controller.view)
        } else {
            cameraCloseVideoForPaging()
            let controller = PhotoViewController(url: url)
            controller.media = media
            controller.display = display
            photoViewer = controller
            showAppOverlay(controller, animated: false)
            if let image = MediaImage.load(url, maximumDimension: 4096) {
                controller.showPagedImage(image, url: url)
            }
            controller.view.transform = CGAffineTransform(translationX: enterX, y: 0)
            attachPaging(to: controller.view)
        }
        keepPlaybackIndex = false
    }

    func cameraCloseVideoForPaging() {
        keepPlaybackIndex = true
        playbackCamera?.closeLibraryVideo(animated: false)
        keepPlaybackIndex = false
    }

}
