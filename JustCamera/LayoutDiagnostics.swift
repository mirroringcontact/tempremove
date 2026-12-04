import UIKit
import AVFoundation
import AVKit

@MainActor
enum LayoutDiagnostics {
    private static var lastOutput: [String: String] = [:]

    private static func log(_ text: String, label: String) {
        guard lastOutput[label] != text else { return }
        lastOutput[label] = text
//        print("[Layout] \(label)\n\(text)")
    }

    static func view(_ view: UIView, label: String) {
        var lines = [
            "frame=\(view.frame) bounds=\(view.bounds)",
            "safeArea=\(view.safeAreaInsets) safeFrame=\(view.safeAreaLayoutGuide.layoutFrame)",
            "transform=\(view.transform) clips=\(view.clipsToBounds)"
        ]
        if let parent = view.superview {
            lines.append("parent=\(type(of: parent)) frame=\(parent.frame) bounds=\(parent.bounds)")
        }
        if let window = view.window {
            lines.append("inWindow=\(view.convert(view.bounds, to: window))")
            lines.append("window frame=\(window.frame) bounds=\(window.bounds) safeArea=\(window.safeAreaInsets)")
            let screen = window.screen
            lines.append("screen bounds=\(screen.bounds) nativeBounds=\(screen.nativeBounds) scale=\(screen.scale) nativeScale=\(screen.nativeScale)")
            lines.append("displayMode=\(String(describing: screen.currentMode?.size)) overscan=\(screen.overscanCompensation.rawValue) overscanInsets=\(screen.overscanCompensationInsets)")
            lines.append("mirrorsScreen=\(String(describing: screen.mirrored))")
            if let scene = window.windowScene {
                lines.append("scene role=\(scene.session.role.rawValue) orientation=\(scene.effectiveGeometry.interfaceOrientation.rawValue) sceneFrame=\(scene.coordinateSpace.bounds)")
            }
        }
        if let scroll = view as? UIScrollView {
            lines.append("scroll contentSize=\(scroll.contentSize) inset=\(scroll.contentInset) adjustedInset=\(scroll.adjustedContentInset) zoom=\(scroll.zoomScale)")
        }
        log(lines.joined(separator: "\n"), label: label)
    }

    static func layer(_ layer: CALayer, label: String) {
        var text = "frame=\(layer.frame) bounds=\(layer.bounds) position=\(layer.position) transform=\(layer.transform)"
        if let preview = layer as? AVCaptureVideoPreviewLayer {
            text += "\ngravity=\(preview.videoGravity.rawValue) angle=\(String(describing: preview.connection?.videoRotationAngle))"
        }
        if let video = layer as? AVPlayerLayer {
            text += "\ngravity=\(video.videoGravity.rawValue) videoRect=\(video.videoRect) ready=\(video.isReadyForDisplay)"
        }
        log(text, label: label)
    }

    static func player(_ controller: AVPlayerViewController) {
        view(controller.view, label: "Player.view")
        log("videoBounds=\(controller.videoBounds) ready=\(controller.isReadyForDisplay)", label: "Player.videoBounds")
        if let overlay = controller.contentOverlayView {
            view(overlay, label: "Player.overlay")
        }
        if let player = controller.player {
            let audio = AVAudioSession.sharedInstance()
            let routes = audio.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            let text = "gravity=\(controller.videoGravity.rawValue) externalGravity=\(player.externalPlaybackVideoGravity.rawValue)\nexternalActive=\(player.isExternalPlaybackActive) externalAllowed=\(player.allowsExternalPlayback) autoExternal=\(player.usesExternalPlaybackWhileExternalScreenIsActive)\npresentationSize=\(String(describing: player.currentItem?.presentationSize)) itemStatus=\(String(describing: player.currentItem?.status.rawValue))\naudioCategory=\(audio.category.rawValue) mode=\(audio.mode.rawValue) outputs=\(routes)"
            log(text, label: "Player.state")
        }
        logVideoLayers(controller.view.layer, depth: 0)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                view(window, label: "ConnectedWindow.\(scene.session.persistentIdentifier).\(ObjectIdentifier(window))")
            }
        }
    }

    private static func logVideoLayers(_ current: CALayer, depth: Int) {
        guard depth < 12 else { return }
        if current is AVPlayerLayer {
            layer(current, label: "Player.videoLayer.\(ObjectIdentifier(current))")
        }
        for child in current.sublayers ?? [] { logVideoLayers(child, depth: depth + 1) }
    }
}
