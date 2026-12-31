import AVFoundation

/// What `CaptureEngine` reports to the camera screen.
public enum CaptureState: Equatable, Sendable {
    case idle
    /// Inputs and outputs are in place; the preview layer can attach. Not running yet.
    case configured(CaptureQuality)
    case running
    /// `inBackground`: the system paused the camera because the app left the foreground;
    /// it resumes by itself and needs no message.
    case interrupted(reason: Int, inBackground: Bool)
    case failed(message: String)
    case permissionDenied(camera: Bool, microphone: Bool)

    /// The user-facing text for a missing permission.
    public static func permissionMessage(camera: Bool, microphone: Bool) -> String {
        switch (camera, microphone) {
        case (true, true):
            return "Нет доступа к камере и микрофону. Разрешите их в Настройках, чтобы снимать видео."
        case (true, false):
            return "Нет доступа к камере. Разрешите его в Настройках, чтобы снимать видео."
        default:
            return "Нет доступа к микрофону. Разрешите его в Настройках, чтобы записывать звук."
        }
    }

    /// The user-facing text for an `AVCaptureSession.InterruptionReason`.
    public static func interruptionMessage(reason: Int) -> String {
        switch AVCaptureSession.InterruptionReason(rawValue: reason) {
        case .audioDeviceInUseByAnotherClient:
            return "Микрофон занят, например звонком. Камера включится, когда он освободится."
        case .videoDeviceInUseByAnotherClient:
            return "Камеру использует другое приложение. Закройте его, и она включится."
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            return "Камера не работает, пока на экране открыто несколько приложений."
        case .videoDeviceNotAvailableDueToSystemPressure:
            return "iPhone перегрелся или перегружен. Дайте ему остыть, и камера включится."
        default:
            return "Камера временно недоступна. Попробуйте чуть позже."
        }
    }
}

/// Whether the app may use a capture device, from `AVCaptureDevice.authorizationStatus`.
enum CapturePermission: Equatable, Sendable {
    case granted
    case denied
    case undetermined

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .granted
        case .notDetermined: self = .undetermined
        default: self = .denied
        }
    }
}
