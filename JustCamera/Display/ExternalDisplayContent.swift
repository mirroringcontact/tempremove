import AVFoundation
import UIKit

/// What the TV shows: the live camera, or a library photo or video with the part of it
/// the phone currently shows (normalized viewport) and the video's rotation.
struct ExternalDisplayContent: Equatable {
    enum Media: Equatable {
        case camera
        case photo(UIImage)
        case video(AVPlayer)

        static func == (lhs: Media, rhs: Media) -> Bool {
            switch (lhs, rhs) {
            case (.camera, .camera): return true
            case let (.photo(a), .photo(b)): return a === b
            case let (.video(a), .video(b)): return a === b
            default: return false
            }
        }
    }

    static let fullViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let camera = ExternalDisplayContent(media: .camera)

    var media: Media
    var viewport: CGRect = fullViewport
    var quarterTurns = 0

    var showsLibraryMedia: Bool { media != .camera }

    /// Live camera frames are on screen: alone, or behind library video shown in a window.
    func showsCamera(videoFullScreen: Bool) -> Bool {
        switch media {
        case .camera: return true
        case .photo: return false
        case .video: return !videoFullScreen
        }
    }

    /// The TV scene stays connected while it has something to show: the camera when the
    /// library is closed, or library media at any time.
    static func sceneEnabled(content: ExternalDisplayContent, isLibraryOpen: Bool) -> Bool {
        content.showsLibraryMedia || !isLibraryOpen
    }
}
