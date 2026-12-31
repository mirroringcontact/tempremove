import AVFoundation

public enum CaptureQuality: Equatable, Sendable {
    case uhd4K
    case hd1920

    public var title: String {
        switch self {
        case .uhd4K:
            return "4K"
        case .hd1920:
            return "1920"
        }
    }

    public func toggled() -> CaptureQuality {
        switch self {
        case .uhd4K:
            return .hd1920
        case .hd1920:
            return .uhd4K
        }
    }

    func preset(supports4K: Bool) -> AVCaptureSession.Preset {
        if self == .uhd4K, supports4K {
            return .hd4K3840x2160
        }
        return .hd1920x1080
    }
}
