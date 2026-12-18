import UIKit

/// Showing and closing screens. Every screen is a child of the camera controller,
/// laid over the camera preview, so capture keeps its layer and the TV keeps its scene.
extension AppCoordinator {
    /// The preview is drawn 1% outside the camera view. The lock screen overhangs by more than that,
    /// so a rotating launch cannot show a strip of the picture around the PIN.
    private static let lockCoverOutset: CGFloat = 24

    private static func openEvent(for controller: UIViewController) -> AppRoute.Event? {
        switch controller {
        case is MediaViewerController: return .openViewer
        case is PhotoEditorViewController, is VideoEditorViewController: return .openEditor
        default: return nil
        }
    }

    private static func closeEvent(for controller: UIViewController) -> AppRoute.Event? {
        switch controller {
        case is MediaViewerController: return .closeViewer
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
        installEdgeSwipe(on: library)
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

    func closeLibrary() { closeLibrary(slidingFrom: nil) }

    /// `slidingFrom` is the offset the finger left the library at: the close then continues the swipe.
    private func closeLibrary(slidingFrom offset: CGFloat?) {
        guard let library = libraryController, !isTransitioning, overlays.isEmpty else { return }
        apply(.closeLibrary)
        isTransitioning = true
        library.willMove(toParent: nil)
        library.beginAppearanceTransition(false, animated: true)
        let finish = { [weak self] in
            library.view.removeFromSuperview()
            library.endAppearanceTransition()
            library.removeFromParent()
            guard let self, libraryController === library else { return }
            libraryController = nil
            edgeSwipe = nil
            isTransitioning = false
            display.setLibraryOpen(false)
            host?.setRecordingDimSuppressed(false)
            host?.endLibraryPlayback()
            host?.resumeCaptureSession()
            host?.becomeFirstResponder()
            host?.refreshInterfaceOrientation()
        }
        if let offset {
            let width = library.view.bounds.width
            let duration = max(0.12, 0.28 * Double(1 - offset / max(width, 1)))
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
                library.view.transform = CGAffineTransform(translationX: width, y: 0)
                library.view.layer.shadowOpacity = 0
            } completion: { [weak self] _ in
                // A portrait library goes behind a black cover; the camera comes out of it already in landscape.
                if self?.host?.turnToLandscapeCovered(showingCover: false, whileCovered: finish) != true { finish() }
            }
            return
        }
        // A portrait library goes behind a black cover; the camera comes out of it already in landscape.
        if host?.turnToLandscapeCovered(whileCovered: finish) == true { return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn]) {
            library.view.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                library.view.transform = CGAffineTransform(translationX: 0, y: 36)
            }
        } completion: { _ in finish() }
    }

    // MARK: Swipe back

    private func installEdgeSwipe(on library: VideoLibraryViewController) {
        let swipe = LibraryEdgeSwipe(view: library.view)
        swipe.canBegin = { [weak self, weak library] in
            guard let self, let library else { return false }
            return libraryController === library && !isTransitioning && overlays.isEmpty && route == .library
        }
        swipe.onPhase = { [weak self, weak library] phase in
            guard let self, let library, libraryController === library else { return }
            let layer = library.view.layer
            let width = max(library.view.bounds.width, 1)
            switch phase {
            case .began:
                host?.setRecordingDimSuppressed(true)
                layer.shadowColor = UIColor.black.cgColor
                layer.shadowRadius = 14
                layer.shadowOffset = CGSize(width: -4, height: 0)
                layer.shadowOpacity = 0.5
            case .moved(let x):
                library.view.transform = CGAffineTransform(translationX: x, y: 0)
            case .ended(let x, let velocity):
                if x > width * 0.4 || velocity > 600 {
                    closeLibrary(slidingFrom: x)
                } else {
                    cancelSwipe(library)
                }
            case .cancelled:
                cancelSwipe(library)
            }
        }
        edgeSwipe = swipe
    }

    private func cancelSwipe(_ library: VideoLibraryViewController) {
        host?.setRecordingDimSuppressed(false)
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            library.view.transform = .identity
            library.view.layer.shadowOpacity = 0
        }
    }

    // MARK: Overlays

    func showOverlay(_ controller: UIViewController, animated: Bool = true) {
        guard let host, let window = host.view.window else { return }
        if let event = Self.openEvent(for: controller) { apply(event) }
        overlays.append(controller)
        host.addChild(controller)
        controller.beginAppearanceTransition(true, animated: animated)
        if controller is LibraryPasswordController {
            pinLockCover(controller.view, to: host)
        } else {
            controller.view.frame = fullScreenFrame(in: host, window: window)
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.view.addSubview(controller.view)
        }
        controller.view.accessibilityViewIsModal = true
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

    private func pinLockCover(_ cover: UIView, to host: ViewController) {
        let outset = Self.lockCoverOutset
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.frame = host.view.bounds.insetBy(dx: -outset, dy: -outset)
        host.view.addSubview(cover)
        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: host.view.leadingAnchor, constant: -outset),
            cover.trailingAnchor.constraint(equalTo: host.view.trailingAnchor, constant: outset),
            cover.topAnchor.constraint(equalTo: host.view.topAnchor, constant: -outset),
            cover.bottomAnchor.constraint(equalTo: host.view.bottomAnchor, constant: outset)
        ])
        host.view.layoutIfNeeded()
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
}
