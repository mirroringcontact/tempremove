import AVKit
import UIKit

/// Owns navigation for one window scene: which route is up, the overlay stack,
/// the library and its video player, the lock screen and the privacy curtain.
/// The camera controller is only the container view all of this is shown in.
@MainActor
final class AppCoordinator {
    let environment: AppEnvironment
    private(set) weak var host: ViewController?
    private(set) var route: AppRoute

    var overlays: [UIViewController] = []
    var closingOverlays: Set<ObjectIdentifier> = []
    var videoController: AVPlayerViewController?
    var onVideoClosed: (() -> Void)?
    var libraryController: VideoLibraryViewController?
    weak var lockController: LibraryPasswordController?
    var isTransitioning = false

    private var curtain: UIView?
    private var accessObservation: AccessObservation?

    var access: AccessSession { environment.access }
    var display: ExternalDisplayService { environment.display }
    var isLibraryOpen: Bool { libraryController != nil }
    /// True when nothing covers the camera preview.
    var isCameraFrontmost: Bool { libraryController == nil && overlays.isEmpty }

    init(environment: AppEnvironment, host: ViewController) {
        self.environment = environment
        self.host = host
        route = environment.access.isLocked ? .locked : .camera
        accessObservation = environment.access.observe { [weak self] state in
            self?.accessChanged(state)
        }
    }

    /// The coordinator of the scene `controller` is shown in.
    static func of(_ controller: UIViewController) -> AppCoordinator? {
        if let scene = controller.viewIfLoaded?.window?.windowScene,
           let delegate = scene.delegate as? SceneDelegate {
            return delegate.coordinator
        }
        var current: UIViewController? = controller
        while let candidate = current {
            if let camera = candidate as? ViewController { return camera.coordinator }
            current = candidate.parent
        }
        return nil
    }

    /// Moves to the route `event` leads to. Events that make no sense from the
    /// current route are ignored, so a stale callback cannot corrupt the state.
    @discardableResult
    func apply(_ event: AppRoute.Event) -> Bool {
        guard let next = AppRoute.next(from: route, on: event) else {
            #if DEBUG
            print("AppCoordinator: ignored \(event) in \(route)")
            #endif
            return false
        }
        route = next
        return true
    }

    // MARK: Scene lifecycle

    func sceneWillResignActive() {
        showCurtain()
    }

    func sceneDidBecomeActive() {
        presentLockIfNeeded()
        hideCurtain()
    }

    func sceneWillEnterForeground() {
        access.noteWillEnterForeground()
        presentLockIfNeeded()
    }

    func sceneDidEnterBackground() {
        // The camera stops in the background anyway; finish the file instead of leaving it open.
        host?.stopRecordingForBackground()
        access.noteEnteredBackground()
    }

    func cameraDidAppear() {
        presentLockIfNeeded()
    }

    // MARK: Lock

    private func accessChanged(_ state: AccessSession.State) {
        guard state == .locked, route != .locked else { return }
        lockNow()
    }

    private func lockNow() {
        tearDownForLock()
        apply(.lock)
        presentLockIfNeeded()
    }

    func presentLockIfNeeded() {
        guard access.isLocked else { return }
        if route != .locked {
            lockNow()
            return
        }
        guard lockController == nil, let host, host.view.window != nil else { return }
        let password = LibraryPasswordController(access: access)
        password.allowsCancel = false
        password.onSubmit = { [weak self] _ in self?.didUnlock() }
        lockController = password
        showOverlay(password)
    }

    private func didUnlock() {
        lockController = nil
        apply(.unlocked)
        host?.endLibraryPlayback()
        host?.resumeCaptureSession()
        host?.becomeFirstResponder()
        host?.refreshInterfaceOrientation()
    }

    /// Closes the library, viewers, editors and alerts at once and cancels their
    /// background work, so nothing of the library stays on screen or keeps running
    /// behind the lock. The lock screen itself, if already up, stays.
    func tearDownForLock() {
        let covering = overlays.filter { $0 !== lockController }
        for controller in covering.reversed() {
            overlays.removeAll { $0 === controller }
            closingOverlays.remove(ObjectIdentifier(controller))
            (controller as? PendingWorkCancelling)?.cancelPendingWork()
            if controller.presentedViewController != nil { controller.dismiss(animated: false) }
            removeImmediately(controller)
        }

        if let controller = videoController {
            controller.player?.pause()
            removeImmediately(controller)
            videoController = nil
            onVideoClosed = nil
            display.showCamera()
        }

        if let library = libraryController {
            library.cancelPendingWork()
            if library.presentedViewController != nil { library.dismiss(animated: false) }
            removeImmediately(library)
            libraryController = nil
        }

        isTransitioning = false
        if overlays.isEmpty { host?.view.accessibilityElements = nil }
        display.setLibraryOpen(false)
        host?.endLibraryPlayback()
        host?.resumeCaptureSession()
        host?.becomeFirstResponder()
    }

    func removeImmediately(_ controller: UIViewController) {
        controller.willMove(toParent: nil)
        let visible = controller.view.window != nil && !controller.view.isHidden
        if visible { controller.beginAppearanceTransition(false, animated: false) }
        controller.view.transform = .identity
        controller.view.removeFromSuperview()
        if visible { controller.endAppearanceTransition() }
        controller.removeFromParent()
    }

    // MARK: Privacy curtain

    /// Covers the window while the scene is inactive, so the app switcher snapshot
    /// and anything looking over the shoulder see black instead of library content.
    private func showCurtain() {
        guard curtain == nil, let window = host?.view.window else { return }
        let cover = UIView(frame: window.bounds)
        cover.backgroundColor = .black
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.accessibilityElementsHidden = true
        window.addSubview(cover)
        curtain = cover
    }

    private func hideCurtain() {
        curtain?.removeFromSuperview()
        curtain = nil
    }
}
