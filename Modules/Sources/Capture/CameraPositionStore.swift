import AVFoundation

/// Remembers which camera, front or back, was used last, so the next launch opens the same one.
struct CameraPositionStore {
    private static let key = "camera.lastPosition"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Back until the user has switched cameras.
    var position: AVCaptureDevice.Position {
        defaults.integer(forKey: Self.key) == AVCaptureDevice.Position.front.rawValue ? .front : .back
    }

    func save(_ position: AVCaptureDevice.Position) {
        defaults.set(position.rawValue, forKey: Self.key)
    }
}
