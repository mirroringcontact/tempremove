import AVKit
import UIKit

/// Showing and closing screens. Every screen is a child of the camera controller,
/// laid over the camera preview, so capture keeps its layer and the TV keeps its scene.
extension AppCoordinator {
    private static func openEvent(for controller: UIViewController) -> AppRoute.Event? {
        switch controller {
        case is PhotoViewController: return .openViewer
        case is PhotoEditorViewController, is VideoEditorViewController: return .openEditor
        default: return nil
        }
    }

    private static func closeEvent(for controller: UIViewController) -> AppRoute.Event? {
        switch controller {
        case is PhotoViewController: return .closeViewer
        case is PhotoEditorViewController, is VideoEditorViewController: return .closeEditor
        default: return nil
        }
    }

    private func fullScreenFrame(in host: ViewController, window: UIWindow) -> CGRect {
        host.view.convert(window.screen.bounds, from: window.screen.coordinateSpace)
    }

    // MARK: Library

    func presentLibrary() {
        guard route == .camera, libraryController == nil, !isTransitioning, overlays.isEmpty,
              let profile = access.currentProfile, let host, let window = host.view.window else { return }
        apply(.openLibrary)
        let library = VideoLibraryViewController(profile: profile, media: environment.media,
                                                 display: display, edits: environment.edits)
        library.appCoordinator = self
        library.onClose = { [weak self] in self?.closeLibrary() }
        libraryController = library
        isTransitioning = true
        display.setLibraryOpen(true)
        host.addChild(library)
        library.beginAppearanceTransition(true, animated: true)
        library.view.frame = fullScreenFrame(in: host, window: window)
        library.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        library.view.accessibilityViewIsModal = true
        host.view.addSubview(library.view)
        host.refreshInterfaceOrientation()
        library.view.layoutIfNeeded()
        library.view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            library.view.transform = CGAffineTransform(translationX: 0, y: 36)
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut]) {
            library.view.alpha = 1
            library.view.transform = .identity
        } completion: { [weak self, weak host] _ in
            guard let host else { return }
            library.didMove(toParent: host)
            library.endAppearanceTransition()
            if self?.libraryController === library { self?.isTransitioning = false }
        }
    }

    func closeLibrary() {
        guard let library = libraryController, !isTransitioning, overlays.isEmpty, videoController == nil else { return }
        apply(.closeLibrary)
        isTransitioning = true
        library.willMove(toParent: nil)
        library.beginAppearanceTransition(false, animated: true)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn]) {
            library.view.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                library.view.transform = CGAffineTransform(translationX: 0, y: 36)
            }
        } completion: { [weak self] _ in
            library.view.removeFromSuperview()
            library.endAppearanceTransition()
            library.removeFromParent()
            guard let self, libraryController === library else { return }
            libraryController = nil
            isTransitioning = false
            display.setLibraryOpen(false)
            host?.endLibraryPlayback()
            host?.resumeCaptureSession()
            host?.becomeFirstResponder()
            host?.refreshInterfaceOrientation()
        }
    }

    // MARK: Overlays

    func showOverlay(_ controller: UIViewController, animated: Bool = true) {
        guard let host, let window = host.view.window else { return }
        if let event = Self.openEvent(for: controller) { apply(event) }
        overlays.append(controller)
        host.addChild(controller)
        controller.beginAppearanceTransition(true, animated: animated)
        controller.view.frame = fullScreenFrame(in: host, window: window)
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.accessibilityViewIsModal = true
        host.view.addSubview(controller.view)
        host.view.accessibilityElements = [controller.view as Any]
        host.refreshInterfaceOrientation()
        let finish = { [weak host] in
            guard let host else { return }
            controller.didMove(toParent: host)
            controller.endAppearanceTransition()
        }
        if animated {
            controller.view.alpha = 0
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 1 }, completion: { _ in finish() })
        } else {
            controller.view.alpha = 1
            finish()
        }
    }

    func closeOverlay(_ controller: UIViewController, animated: Bool = true, completion: (() -> Void)? = nil) {
        let identifier = ObjectIdentifier(controller)
        guard overlays.last === controller, !closingOverlays.contains(identifier) else { return }
        if let event = Self.closeEvent(for: controller) { apply(event) }
        closingOverlays.insert(identifier)
        controller.willMove(toParent: nil)
        controller.beginAppearanceTransition(false, animated: animated)
        let finish = { [weak self] in
            controller.view.transform = .identity
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
            controller.removeFromParent()
            guard let self else { return }
            overlays.removeAll { $0 === controller }
            closingOverlays.remove(identifier)
            if let top = overlays.last {
                host?.view.accessibilityElements = [top.view as Any]
            } else if let player = videoController {
                host?.view.accessibilityElements = [player.view as Any]
            } else {
                host?.view.accessibilityElements = nil
            }
            host?.refreshInterfaceOrientation()
            completion?()
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 0 }, completion: { _ in finish() })
        } else {
            finish()
        }
    }

    // MARK: Library video

    /// Stops capture so the library player gets the audio session. Calls back on the main thread.
    func beginLibraryPlayback(completion: @escaping (Error?) -> Void) {
        guard let host else {
            completion(CocoaError(.featureUnsupported))
            return
        }
        host.beginLibraryPlayback(completion: completion)
    }

    func endLibraryPlayback() {
        host?.endLibraryPlayback()
    }

    func showLibraryVideo(_ controller: AVPlayerViewController, onClose: @escaping () -> Void,
                          animated: Bool = true, coveringOverlays: Bool = false) -> Bool {
        guard let library = libraryController, videoController == nil,
              coveringOverlays || overlays.isEmpty, !isTransitioning,
              let host, let window = host.view.window else { return false }
        apply(.openViewer)
        isTransitioning = true
        videoController = controller
        onVideoClosed = onClose
        library.beginAppearanceTransition(false, animated: false)
        library.view.isHidden = true
        library.endAppearanceTransition()

        host.addChild(controller)
        controller.beginAppearanceTransition(true, animated: animated)
        controller.view.frame = fullScreenFrame(in: host, window: window)
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(controller.view)
        host.view.accessibilityElements = [controller.view as Any]
        if let libraryPlayer = controller as? LibraryPlayerViewController {
            libraryPlayer.onClose = { [weak self] in self?.closeLibraryVideo() }
        }
        if let player = controller.player {
            display.showVideo(player)
        }
        controller.view.layoutIfNeeded()
        let finish = { [weak self, weak host] in
            guard let self, let host, videoController === controller else { return }
            controller.didMove(toParent: host)
            controller.endAppearanceTransition()
            isTransitioning = false
            controller.player?.play()
        }
        if animated {
            controller.view.alpha = 0
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 1 }, completion: { _ in finish() })
        } else {
            controller.view.alpha = 1
            finish()
        }
        return true
    }

    func closeLibraryVideo(animated: Bool = true) {
        guard let controller = videoController, !isTransitioning else { return }
        apply(.closeViewer)
        isTransitioning = true
        controller.player?.pause()
        controller.willMove(toParent: nil)
        controller.beginAppearanceTransition(false, animated: animated)
        let finish = { [weak self] in
            controller.view.transform = .identity
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
            controller.removeFromParent()
            guard let self, videoController === controller else { return }
            host?.view.accessibilityElements = nil
            videoController = nil
            let onClose = onVideoClosed
            onVideoClosed = nil
            onClose?()
            display.showCamera()
            libraryController?.beginAppearanceTransition(true, animated: false)
            libraryController?.view.isHidden = false
            libraryController?.endAppearanceTransition()
            isTransitioning = false
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: { controller.view.alpha = 0 }, completion: { _ in finish() })
        } else {
            finish()
        }
    }
}
