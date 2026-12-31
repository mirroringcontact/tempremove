import CoreGraphics

/// The zoom button cycles 1× → 2× → 4× → 1×. Switching cameras starts again at 1×.
enum ZoomLevel: CGFloat, Sendable {
    case defaultZoom = 1.0
    case medium = 2.0
    case max = 4.0

    var next: ZoomLevel {
        switch self {
        case .defaultZoom: return .medium
        case .medium: return .max
        case .max: return .defaultZoom
        }
    }

    /// The factor to apply on a device that cannot zoom past `deviceMaximum`.
    func factor(deviceMaximum: CGFloat) -> CGFloat {
        min(rawValue, deviceMaximum)
    }
}
