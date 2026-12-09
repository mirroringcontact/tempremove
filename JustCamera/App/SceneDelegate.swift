import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?


    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        guard let windowScene = scene as? UIWindowScene, let window,
              let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
        let environment = appDelegate.environment
        let media = environment.media
        Task.detached(priority: .utility) {
            media.prepare()
            let report = await media.recoverStaging()
            #if DEBUG
            print("Staging recovery: \(report)")
            #endif
        }
        (window.rootViewController as? ViewController)?.environment = environment
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        let screen = windowScene.screen
        window.frame = windowScene.coordinateSpace.convert(screen.bounds, from: screen.coordinateSpace)
        if let rootView = window.rootViewController?.view {
            rootView.frame = window.convert(screen.bounds, from: screen.coordinateSpace)
            rootView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // Called as the scene is being released by the system.
        // This occurs shortly after the scene enters the background, or when its session is discarded.
        // Release any resources associated with this scene that can be re-created the next time the scene connects.
        // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.noteBecameActive()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.noteReturnedToForeground()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.noteEnteredBackground()
    }


}
