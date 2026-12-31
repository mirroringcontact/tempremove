//
//  AppDelegate.swift
//  JustCamera
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    lazy var environment = AppEnvironment.live()
    /// Portrait exists only so Hidden-album Face ID can rotate the photo picker.
    /// The rest of the time both landscape orientations are allowed.
    private var allowsPortrait = false

    func setPortraitAllowed(_ allowed: Bool) {
        allowsPortrait = allowed
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.session.role == .windowApplication {
            let hostKeepsPortrait = (scene.windows.first?.rootViewController as? ViewController)?.allowsPortraitScreens == true
            if !allowed && !hostKeepsPortrait {
                let mask = landscapeMaskAfterPortrait(
                    device: UIDevice.current.orientation,
                    interface: scene.effectiveGeometry.interfaceOrientation
                )
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { @Sendable _ in }
            }
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        let hostWantsPortrait = (window?.rootViewController as? ViewController)?.allowsPortraitScreens == true
        return allowsPortrait || hostWantsPortrait ? .allButUpsideDown : .landscape
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Override point for customization after application launch.
        UIApplication.shared.isIdleTimerDisabled = true
        return true
    }

    // MARK: UISceneSession Lifecycle

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Called when the user discards a scene session.
        // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
        // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
    }
}

/// Device landscapeLeft is interface landscapeRight, and the other way around.
func landscapeMaskAfterPortrait(device: UIDeviceOrientation, interface: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
    switch device {
    case .landscapeLeft:
        return .landscapeRight
    case .landscapeRight:
        return .landscapeLeft
    default:
        return interface == .landscapeLeft ? .landscapeLeft : .landscapeRight
    }
}


